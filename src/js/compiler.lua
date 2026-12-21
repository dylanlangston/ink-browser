if package and package.loaded and package.loaded['src/js/compiler.lua'] then
  return package.loaded['src/js/compiler.lua']
end

-- Single-pass JavaScript to flat bytecode compiler (ES5-like subset).
local Lexer = dofile('src/js/lexer.lua')
local Op = dofile('src/js/opcodes.lua')

local Compiler = {}
Compiler.__index = Compiler

local BINARY = {
  ['||'] = { 1, Op.JTRUE, 'and' },
  ['&&'] = { 2, Op.JFALSE, 'and' },
  ['|'] = { 3, Op.BOR },
  ['^'] = { 4, Op.BXOR },
  ['&'] = { 5, Op.BAND },
  ['=='] = { 6, Op.EQ },
  ['!='] = { 6, Op.NEQ },
  ['==='] = { 6, Op.SEQ },
  ['!=='] = { 6, Op.SNEQ },
  ['<'] = { 7, Op.LT },
  ['<='] = { 7, Op.LE },
  ['>'] = { 7, Op.GT },
  ['>='] = { 7, Op.GE },
  ['in'] = { 7, Op.IN },
  ['instanceof'] = { 7, Op.INSTANCEOF },
  ['<<'] = { 8, Op.SHL },
  ['>>'] = { 8, Op.SHR },
  ['>>>'] = { 8, Op.USHR },
  ['+'] = { 9, Op.ADD },
  ['-'] = { 9, Op.SUB },
  ['*'] = { 10, Op.MUL },
  ['/'] = { 10, Op.DIV },
  ['%'] = { 10, Op.MOD },
  ['**'] = { 11, Op.POW, 'right' },
}

local ASSIGN_BIN = {
  ['+='] = Op.ADD,
  ['-='] = Op.SUB,
  ['*='] = Op.MUL,
  ['/='] = Op.DIV,
  ['%='] = Op.MOD,
  ['&='] = Op.BAND,
  ['|='] = Op.BOR,
  ['^='] = Op.BXOR,
  ['<<='] = Op.SHL,
  ['>>='] = Op.SHR,
  ['>>>='] = Op.USHR,
  ['**='] = Op.POW,
}

local ASSIGN_OPS = { ['='] = true }
for k in pairs(ASSIGN_BIN) do
  ASSIGN_OPS[k] = true
end

local function new_func(parent, name, params, is_global)
  return {
    parent = parent,
    name = name or '',
    params = params or {},
    vars = {},
    var_set = {},
    code = {},
    consts = {},
    str_map = {},
    jumps = {},
    hoisted = {},
    temp = 0,
    is_global = is_global == true,
    loops = {},
  }
end

local function add_var(f, name)
  if not f.var_set[name] then
    f.var_set[name] = true
    f.vars[#f.vars + 1] = name
  end
end

local function str_const(f, s)
  local hit = f.str_map[s]
  if hit then
    return hit
  end
  local idx = #f.consts + 1
  f.consts[idx] = s
  f.str_map[s] = idx
  return idx
end

local function add_const(f, value)
  f.consts[#f.consts + 1] = value
  return #f.consts
end

local function emit(f, ...)
  local code = f.code
  local args = { ... }
  for i = 1, #args do
    code[#code + 1] = args[i]
  end
end

local function emit_jump(f, op)
  local pos = #f.code + 2
  f.code[#f.code + 1] = op
  f.code[#f.code + 1] = 0
  f.jumps[#f.jumps + 1] = pos
  return pos
end

local function patch(f, pos, target)
  f.code[pos] = target
end

local function here(f)
  return #f.code + 1
end

function Compiler.new(source)
  return setmetatable({ lx = Lexer.new(source), f = nil, root = nil }, Compiler)
end

function Compiler:fail(msg)
  error('SyntaxError: ' .. msg .. ' (line ' .. self.lx.line .. ')', 0)
end

function Compiler:advance()
  self.lx:next()
end

function Compiler:is_punc(v)
  return self.lx.type == 'punc' and self.lx.value == v
end

function Compiler:is_kw(v)
  return self.lx.type == 'kw' and self.lx.value == v
end

function Compiler:accept_punc(v)
  if self:is_punc(v) then
    self:advance()
    return true
  end
  return false
end

function Compiler:accept_kw(v)
  if self:is_kw(v) then
    self:advance()
    return true
  end
  return false
end

function Compiler:expect_punc(v)
  if not self:is_punc(v) then
    self:fail("expected '" .. v .. "', got " .. tostring(self.lx.value or self.lx.type))
  end
  self:advance()
end

function Compiler:expect_kw(v)
  if not self:is_kw(v) then
    self:fail("expected '" .. v .. "'")
  end
  self:advance()
end

function Compiler:expect_ident()
  if self.lx.type ~= 'ident' then
    self:fail('expected identifier')
  end
  local name = self.lx.value
  self:advance()
  return name
end

function Compiler:prop_name()
  if self.lx.type == 'ident' or self.lx.type == 'kw' or self.lx.type == 'str' then
    local name = self.lx.value
    self:advance()
    return name
  elseif self.lx.type == 'num' then
    local n = self.lx.value
    self:advance()
    return tostring(n)
  end
  self:fail('expected property name')
end

function Compiler:var_ref(name)
  return str_const(self.f, name)
end

function Compiler:snapshot()
  local f, lx = self.f, self.lx
  return #f.code, #f.jumps, lx.pos, lx.line, lx.type, lx.value, lx.flags, lx.regex_ok
end

function Compiler:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
  local f, lx = self.f, self.lx
  for i = #f.code, c0 + 1, -1 do
    f.code[i] = nil
  end
  for i = #f.jumps, j0 + 1, -1 do
    f.jumps[i] = nil
  end
  lx.pos, lx.line, lx.type, lx.value, lx.flags, lx.regex_ok = p0, l0, t0, v0, fl0, ro0
end

function Compiler:temp_var()
  local f = self.f
  f.temp = f.temp + 1
  local name = '$t' .. tostring(f.temp)
  add_var(f, name)
  return str_const(f, name)
end

function Compiler:emit_binary_op(op)
  emit(self.f, BINARY[op][2])
end

function Compiler:parse_expression()
  self:parse_assignment()
  while self:accept_punc(',') do
    emit(self.f, Op.POP)
    self:parse_assignment()
  end
end

function Compiler:parse_args()
  local argc = 0
  self:expect_punc('(')
  if not self:is_punc(')') then
    while true do
      self:parse_assignment()
      argc = argc + 1
      if not self:accept_punc(',') then
        break
      end
    end
  end
  self:expect_punc(')')
  return argc
end

function Compiler:parse_lvalue_ref()
  local f = self.f
  local base = nil
  local stack_has_this = false
  if self.lx.type == 'ident' then
    local name = self.lx.value
    self:advance()
    if not (self:is_punc('.') or self:is_punc('[') or self:is_punc('(')) then
      return { kind = 'var', name = name }
    end
    emit(f, Op.GET_VAR, self:var_ref(name))
    base = 'value'
  elseif self:is_kw('this') then
    self:advance()
    emit(f, Op.GET_THIS)
    base = 'value'
  elseif self:is_punc('(') then
    self:advance()
    self:parse_expression()
    self:expect_punc(')')
    base = 'value'
  elseif self:is_kw('new') then
    self:parse_new_expr()
    base = 'value'
  else
    self:parse_primary_core()
    base = 'value'
  end
  local _ = base
  while true do
    if self:is_punc('(') then
      if not stack_has_this then
        emit(f, Op.PUSH_UNDEF)
      end
      stack_has_this = false
      local argc = self:parse_args()
      emit(f, Op.CALL, argc)
    elseif self:is_punc('.') then
      self:advance()
      local name = self:prop_name()
      emit(f, Op.PUSH_STR, str_const(f, name))
      if self:is_punc('(') then
        emit(f, Op.GET_METHOD)
        stack_has_this = true
      elseif self:is_punc('.') or self:is_punc('[') then
        emit(f, Op.GET_PROP)
      else
        return { kind = 'prop' }
      end
    elseif self:is_punc('[') then
      self:advance()
      self:parse_expression()
      self:expect_punc(']')
      if self:is_punc('(') then
        emit(f, Op.GET_METHOD)
        stack_has_this = true
      elseif self:is_punc('.') or self:is_punc('[') then
        emit(f, Op.GET_PROP)
      else
        return { kind = 'prop' }
      end
    else
      return { kind = 'none' }
    end
  end
end

function Compiler:emit_assign(ref, op, rhs_fn)
  local f = self.f
  if ref.kind == 'var' then
    local idx = self:var_ref(ref.name)
    if op == '=' then
      rhs_fn()
      emit(f, Op.SET_VAR, idx)
    else
      emit(f, Op.GET_VAR, idx)
      rhs_fn()
      emit(f, ASSIGN_BIN[op])
      emit(f, Op.SET_VAR, idx)
    end
  elseif ref.kind == 'prop' then
    if op == '=' then
      rhs_fn()
      emit(f, Op.SET_PROP)
    else
      emit(f, Op.GET_PROP_KEEP)
      rhs_fn()
      emit(f, ASSIGN_BIN[op])
      emit(f, Op.SET_PROP)
    end
  else
    self:fail('invalid assignment target')
  end
end

function Compiler:parse_assignment()
  local c0, j0, p0, l0, t0, v0, fl0, ro0 = self:snapshot()
  self:parse_conditional()
  if self.lx.type == 'punc' and ASSIGN_OPS[self.lx.value] then
    local op = self.lx.value
    self:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
    local ref = self:parse_lvalue_ref()
    if self.lx.type ~= 'punc' or not ASSIGN_OPS[self.lx.value] then
      self:fail('invalid assignment target')
    end
    self:advance()
    self:emit_assign(ref, op, function()
      self:parse_assignment()
    end)
  end
end

function Compiler:parse_conditional()
  self:parse_binary(1)
  if self:accept_punc('?') then
    local f = self.f
    local jfalse = emit_jump(f, Op.JFALSE)
    self:parse_assignment()
    local jend = emit_jump(f, Op.JUMP)
    patch(f, jfalse, here(f))
    self:expect_punc(':')
    self:parse_assignment()
    patch(f, jend, here(f))
  end
end

function Compiler:binary_info()
  local t, v = self.lx.type, self.lx.value
  if t == 'punc' then
    return BINARY[v]
  elseif t == 'kw' and (v == 'in' or v == 'instanceof') then
    return BINARY[v]
  end
  return nil
end

function Compiler:parse_binary(min_prec)
  local f = self.f
  self:parse_unary()
  while true do
    local info = self:binary_info()
    if not info or info[1] < min_prec then
      break
    end
    local prec, opcode, kind = info[1], info[2], info[3]
    local op = self.lx.value
    self:advance()
    if kind == 'and' then
      emit(f, Op.DUP)
      local j = emit_jump(f, opcode)
      emit(f, Op.POP)
      self:parse_binary(prec + 1)
      patch(f, j, here(f))
    else
      local next_prec = op == '**' and prec or prec + 1
      self:parse_binary(next_prec)
      emit(f, opcode)
    end
  end
end

function Compiler:parse_unary()
  local f = self.f
  if self:accept_kw('typeof') then
    local c0, j0, p0, l0, t0, v0, fl0, ro0 = self:snapshot()
    if self.lx.type == 'ident' then
      local name = self.lx.value
      self:advance()
      if not (self:is_punc('.') or self:is_punc('[') or self:is_punc('(')) then
        emit(f, Op.TYPEOF_VAR, self:var_ref(name))
        return
      end
    end
    self:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
    self:parse_unary()
    emit(f, Op.TYPEOF)
    return
  end
  if self:accept_kw('void') then
    self:parse_unary()
    emit(f, Op.POP, Op.PUSH_UNDEF)
    return
  end
  if self:accept_kw('delete') then
    local ref = self:parse_lvalue_ref()
    if ref.kind == 'prop' then
      emit(f, Op.DEL_PROP)
    elseif ref.kind == 'var' then
      emit(f, Op.PUSH_FALSE)
    else
      emit(f, Op.POP, Op.PUSH_TRUE)
    end
    return
  end
  if self:is_punc('++') or self:is_punc('--') then
    local inc = self.lx.value == '++'
    self:advance()
    local ref = self:parse_lvalue_ref()
    if ref.kind == 'none' then
      self:fail('invalid increment target')
    end
    local op = inc and Op.ADD or Op.SUB
    if ref.kind == 'var' then
      local idx = self:var_ref(ref.name)
      emit(f, Op.GET_VAR, idx, Op.PUSH_NUM, 1, op, Op.SET_VAR, idx)
    else
      emit(f, Op.GET_PROP_KEEP, Op.PUSH_NUM, 1, op, Op.SET_PROP)
    end
    return
  end
  if self:is_punc('+') or self:is_punc('-') or self:is_punc('!') or self:is_punc('~') then
    local op = self.lx.value
    self:advance()
    self:parse_unary()
    if op == '+' then
      emit(f, Op.POS)
    elseif op == '-' then
      emit(f, Op.NEG)
    elseif op == '!' then
      emit(f, Op.NOT)
    else
      emit(f, Op.BITNOT)
    end
    return
  end
  self:parse_postfix()
end

function Compiler:parse_postfix()
  local f = self.f
  local c0, j0, p0, l0, t0, v0, fl0, ro0 = self:snapshot()
  if self:is_kw('new') then
    self:parse_new_expr()
  else
    self:parse_primary_core()
  end
  while true do
    if self:is_punc('.') or self:is_punc('[') then
      emit(f, Op.DUP)
      if self:accept_punc('.') then
        local name = self:prop_name()
        emit(f, Op.PUSH_STR, str_const(f, name), Op.GET_PROP)
      else
        self:expect_punc('[')
        self:parse_expression()
        self:expect_punc(']')
        emit(f, Op.GET_PROP)
      end
      if self:is_punc('(') then
        emit(f, Op.SWAP)
        local argc = self:parse_args()
        emit(f, Op.CALL, argc)
      else
        emit(f, Op.SWAP, Op.POP)
      end
    elseif self:is_punc('(') then
      emit(f, Op.PUSH_UNDEF)
      local argc = self:parse_args()
      emit(f, Op.CALL, argc)
    else
      break
    end
  end
  if self:is_punc('++') or self:is_punc('--') then
    self:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
    local ref = self:parse_lvalue_ref()
    if ref.kind == 'none' then
      self:fail('invalid increment target')
    end
    if not (self:is_punc('++') or self:is_punc('--')) then
      self:fail('invalid postfix target')
    end
    local is_inc = self.lx.value == '++'
    self:advance()
    local op = is_inc and Op.ADD or Op.SUB
    if ref.kind == 'var' then
      local idx = self:var_ref(ref.name)
      emit(f, Op.GET_VAR, idx, Op.DUP, Op.PUSH_NUM, 1, op, Op.SET_VAR, idx, Op.POP)
    else
      local tmp = self:temp_var()
      emit(
        f,
        Op.GET_PROP_KEEP,
        Op.DUP,
        Op.SET_VAR,
        tmp,
        Op.POP,
        Op.PUSH_NUM,
        1,
        op,
        Op.SET_PROP,
        Op.POP,
        Op.GET_VAR,
        tmp
      )
    end
  end
end

function Compiler:parse_new_expr()
  local f = self.f
  self:expect_kw('new')
  if self:is_kw('new') then
    self:parse_new_expr()
  else
    self:parse_primary_core()
  end
  while self:is_punc('.') or self:is_punc('[') do
    if self:accept_punc('.') then
      local name = self:prop_name()
      emit(f, Op.PUSH_STR, str_const(f, name), Op.GET_PROP)
    else
      self:expect_punc('[')
      self:parse_expression()
      self:expect_punc(']')
      emit(f, Op.GET_PROP)
    end
  end
  local argc = 0
  if self:is_punc('(') then
    argc = self:parse_args()
  end
  emit(f, Op.NEW, argc)
end

function Compiler:parse_function_body(name, params)
  local parent = self.f
  local child = new_func(parent, name, params, false)
  self.f = child
  self:expect_punc('{')
  while not self:is_punc('}') and self.lx.type ~= 'eof' do
    self:parse_statement()
  end
  self:expect_punc('}')
  local chunk = self:finish_function(child)
  self.f = parent
  return chunk
end

function Compiler:parse_function_expr()
  local f = self.f
  self:expect_kw('function')
  local name = ''
  if self.lx.type == 'ident' then
    name = self.lx.value
    self:advance()
  end
  local params = {}
  self:expect_punc('(')
  if not self:is_punc(')') then
    while true do
      local pname = self:expect_ident()
      params[#params + 1] = pname
      if not self:accept_punc(',') then
        break
      end
    end
  end
  self:expect_punc(')')
  local chunk = self:parse_function_body(name, params)
  local idx = add_const(f, chunk)
  emit(f, Op.MAKE_FUNCTION, idx)
end

function Compiler:parse_primary_core()
  local f, lx = self.f, self.lx
  if lx.type == 'num' then
    emit(f, Op.PUSH_NUM, lx.value)
    self:advance()
  elseif lx.type == 'str' then
    emit(f, Op.PUSH_STR, str_const(f, lx.value))
    self:advance()
  elseif lx.type == 'regex' then
    local idx = add_const(f, { __regex = true, pattern = lx.value, flags = lx.flags or '' })
    emit(f, Op.PUSH_REGEX, idx)
    self:advance()
  elseif lx.type == 'ident' then
    local name = lx.value
    self:advance()
    emit(f, Op.GET_VAR, self:var_ref(name))
  elseif self:is_kw('this') then
    self:advance()
    emit(f, Op.GET_THIS)
  elseif self:is_kw('true') then
    self:advance()
    emit(f, Op.PUSH_TRUE)
  elseif self:is_kw('false') then
    self:advance()
    emit(f, Op.PUSH_FALSE)
  elseif self:is_kw('null') then
    self:advance()
    emit(f, Op.PUSH_NULL)
  elseif self:is_kw('function') then
    self:parse_function_expr()
  elseif self:is_punc('(') then
    self:advance()
    self:parse_expression()
    self:expect_punc(')')
  elseif self:is_punc('[') then
    self:parse_array_literal()
  elseif self:is_punc('{') then
    self:parse_object_literal()
  else
    self:fail('unexpected token ' .. tostring(lx.value or lx.type))
  end
end

function Compiler:parse_array_literal()
  local f = self.f
  self:expect_punc('[')
  emit(f, Op.NEW_ARRAY)
  local index = 0
  if not self:is_punc(']') then
    while true do
      if self:is_punc(',') then
        emit(f, Op.DUP, Op.PUSH_STR, str_const(f, 'length'), Op.PUSH_NUM, index + 1, Op.SET_PROP, Op.POP)
      else
        emit(f, Op.DUP, Op.PUSH_NUM, index)
        self:parse_assignment()
        emit(f, Op.SET_PROP, Op.POP)
      end
      index = index + 1
      if not self:accept_punc(',') then
        break
      end
      if self:is_punc(']') then
        break
      end
    end
  end
  self:expect_punc(']')
end

function Compiler:parse_object_literal()
  local f = self.f
  self:expect_punc('{')
  emit(f, Op.NEW_OBJECT)
  if not self:is_punc('}') then
    while true do
      local key
      if self.lx.type == 'ident' or self.lx.type == 'kw' or self.lx.type == 'str' then
        key = self.lx.value
        self:advance()
      elseif self.lx.type == 'num' then
        key = tostring(self.lx.value)
        self:advance()
      else
        self:fail('bad object literal key')
      end
      self:expect_punc(':')
      emit(f, Op.PUSH_STR, str_const(f, key))
      self:parse_assignment()
      emit(f, Op.INIT_PROP)
      if not self:accept_punc(',') then
        break
      end
      if self:is_punc('}') then
        break
      end
    end
  end
  self:expect_punc('}')
end

function Compiler:parse_var_decl(no_semi)
  local f = self.f
  local kind = self.lx.value
  self:advance()
  local names = {}
  while true do
    local name = self:expect_ident()
    add_var(f, name)
    names[#names + 1] = name
    if self:accept_punc('=') then
      self:parse_assignment()
      emit(f, Op.SET_VAR, self:var_ref(name), Op.POP)
    end
    if not self:accept_punc(',') then
      break
    end
  end
  local _ = kind
  if not no_semi then
    self:accept_punc(';')
  end
  return names
end

function Compiler:parse_block()
  self:expect_punc('{')
  while not self:is_punc('}') and self.lx.type ~= 'eof' do
    self:parse_statement()
  end
  self:expect_punc('}')
end

function Compiler:parse_statement()
  local f = self.f
  if self:is_punc('{') then
    self:parse_block()
  elseif self:is_punc(';') then
    self:advance()
  elseif self:is_kw('var') or self:is_kw('let') or self:is_kw('const') then
    self:parse_var_decl(false)
  elseif self:is_kw('function') then
    self:advance()
    local name = self:expect_ident()
    add_var(f, name)
    local params = {}
    self:expect_punc('(')
    if not self:is_punc(')') then
      while true do
        params[#params + 1] = self:expect_ident()
        if not self:accept_punc(',') then
          break
        end
      end
    end
    self:expect_punc(')')
    local chunk = self:parse_function_body(name, params)
    local idx = add_const(f, chunk)
    f.hoisted[#f.hoisted + 1] = { name = name, const_idx = idx }
  elseif self:is_kw('if') then
    self:advance()
    self:expect_punc('(')
    self:parse_expression()
    self:expect_punc(')')
    local j = emit_jump(f, Op.JFALSE)
    self:parse_statement()
    if self:accept_kw('else') then
      local jend = emit_jump(f, Op.JUMP)
      patch(f, j, here(f))
      self:parse_statement()
      patch(f, jend, here(f))
    else
      patch(f, j, here(f))
    end
  elseif self:is_kw('while') then
    self:advance()
    local top = here(f)
    self:expect_punc('(')
    self:parse_expression()
    self:expect_punc(')')
    local j = emit_jump(f, Op.JFALSE)
    f.loops[#f.loops + 1] = { breaks = {}, continues = {}, continue_to = top, is_loop = true }
    self:parse_statement()
    emit(f, Op.JUMP, top)
    local loop = table.remove(f.loops)
    patch(f, j, here(f))
    for _, pos in ipairs(loop.breaks) do
      patch(f, pos, here(f))
    end
    for _, pos in ipairs(loop.continues) do
      patch(f, pos, top)
    end
  elseif self:is_kw('do') then
    self:advance()
    local top = here(f)
    f.loops[#f.loops + 1] = { breaks = {}, continues = {}, is_loop = true }
    self:parse_statement()
    local loop = table.remove(f.loops)
    self:expect_kw('while')
    self:expect_punc('(')
    local cond = here(f)
    for _, pos in ipairs(loop.continues) do
      patch(f, pos, cond)
    end
    self:parse_expression()
    self:expect_punc(')')
    local j = emit_jump(f, Op.JTRUE)
    patch(f, j, top)
    self:accept_punc(';')
    for _, pos in ipairs(loop.breaks) do
      patch(f, pos, here(f))
    end
  elseif self:is_kw('for') then
    self:parse_for()
  elseif self:is_kw('break') or self:is_kw('continue') then
    local is_break = self.lx.value == 'break'
    self:advance()
    local label = nil
    if self.lx.type == 'ident' then
      label = self.lx.value
      self:advance()
    end
    self:accept_punc(';')
    local target
    if label then
      for i = #f.loops, 1, -1 do
        if f.loops[i].label == label then
          target = f.loops[i]
          break
        end
      end
    else
      for i = #f.loops, 1, -1 do
        if is_break or f.loops[i].is_loop then
          target = f.loops[i]
          break
        end
      end
    end
    if not target then
      self:fail('nothing to ' .. (is_break and 'break' or 'continue') .. ' to')
    end
    if is_break then
      target.breaks[#target.breaks + 1] = emit_jump(f, Op.JUMP)
    else
      target.continues[#target.continues + 1] = emit_jump(f, Op.JUMP)
    end
  elseif self:is_kw('return') then
    self:advance()
    if self:is_punc(';') or self:is_punc('}') or self.lx.type == 'eof' then
      emit(f, Op.PUSH_UNDEF, Op.RETURN)
    else
      self:parse_expression()
      emit(f, Op.RETURN)
    end
    self:accept_punc(';')
  elseif self:is_kw('throw') then
    self:advance()
    self:parse_expression()
    emit(f, Op.THROW)
    self:accept_punc(';')
  elseif self:is_kw('try') then
    self:parse_try()
  elseif self:is_kw('switch') then
    self:parse_switch()
  elseif self:is_kw('debugger') then
    self:advance()
    self:accept_punc(';')
  elseif self:is_kw('with') then
    self:fail('with is not supported')
  elseif self.lx.type == 'ident' and self.lx.value == 'async' then
    self:fail('async/await is not supported')
  else
    self:parse_expression()
    emit(f, Op.POP)
    self:accept_punc(';')
  end
end

function Compiler:parse_for()
  local f = self.f
  self:expect_kw('for')
  self:expect_punc('(')
  local loop = { breaks = {}, continues = {}, is_loop = true }
  local iter_name, iter_of = nil, false
  if self:is_kw('var') or self:is_kw('let') or self:is_kw('const') then
    local c0, j0, p0, l0, t0, v0, fl0, ro0 = self:snapshot()
    self:advance()
    local first = self:expect_ident()
    if self:is_kw('in') or self:is_kw('of') then
      iter_of = self.lx.value == 'of'
      self:advance()
      add_var(f, first)
      iter_name = first
    else
      self:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
      self:parse_var_decl(true)
      self:expect_punc(';')
    end
  elseif not self:is_punc(';') then
    local c0, j0, p0, l0, t0, v0, fl0, ro0 = self:snapshot()
    local ok, ref = pcall(function()
      return self:parse_lvalue_ref()
    end)
    if ok and ref and ref.kind == 'var' and (self:is_kw('in') or self:is_kw('of')) then
      iter_of = self.lx.value == 'of'
      self:advance()
      iter_name = ref.name
      add_var(f, iter_name)
    else
      self:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
      self:parse_expression()
      self:expect_punc(';')
    end
  else
    self:expect_punc(';')
  end
  if iter_name then
    self:parse_expression()
    if iter_of then
      emit(f, Op.ENUM_VALUES)
    else
      emit(f, Op.ENUM_KEYS)
    end
    local keys = self:temp_var()
    local idx = self:temp_var()
    emit(f, Op.SET_VAR, keys, Op.POP, Op.PUSH_NUM, 0, Op.SET_VAR, idx, Op.POP)
    local top = here(f)
    emit(f, Op.GET_VAR, idx, Op.GET_VAR, keys, Op.PUSH_STR, str_const(f, 'length'), Op.GET_PROP)
    emit(f, Op.LT)
    local jend = emit_jump(f, Op.JFALSE)
    emit(f, Op.GET_VAR, keys, Op.GET_VAR, idx, Op.GET_PROP)
    emit(f, Op.SET_VAR, self:var_ref(iter_name), Op.POP)
    loop.continue_to = top
    self:expect_punc(')')
    f.loops[#f.loops + 1] = loop
    self:parse_statement()
    emit(f, Op.GET_VAR, idx, Op.PUSH_NUM, 1, Op.ADD, Op.SET_VAR, idx, Op.POP)
    emit(f, Op.JUMP, top)
    table.remove(f.loops)
    patch(f, jend, here(f))
    for _, pos in ipairs(loop.breaks) do
      patch(f, pos, here(f))
    end
    for _, pos in ipairs(loop.continues) do
      patch(f, pos, top)
    end
    return
  end
  local cond_pc = here(f)
  local jfalse = nil
  if not self:is_punc(';') then
    self:parse_expression()
    jfalse = emit_jump(f, Op.JFALSE)
  end
  self:expect_punc(';')
  local jbody = emit_jump(f, Op.JUMP)
  local step_pc = here(f)
  if not self:is_punc(')') then
    self:parse_expression()
    emit(f, Op.POP)
  end
  self:expect_punc(')')
  emit(f, Op.JUMP, cond_pc)
  patch(f, jbody, here(f))
  loop.continue_to = step_pc
  f.loops[#f.loops + 1] = loop
  self:parse_statement()
  emit(f, Op.JUMP, step_pc)
  local end_pc = here(f)
  if jfalse then
    patch(f, jfalse, end_pc)
  end
  for _, pos in ipairs(loop.breaks) do
    patch(f, pos, end_pc)
  end
  for _, pos in ipairs(loop.continues) do
    patch(f, pos, step_pc)
  end
  table.remove(f.loops)
end

function Compiler:parse_try()
  local f = self.f
  self:expect_kw('try')
  local try_pc = emit_jump(f, Op.TRY)
  self:parse_block()
  emit(f, Op.END_TRY)
  local jend = emit_jump(f, Op.JUMP)
  patch(f, try_pc, here(f))
  if self:is_kw('catch') then
    self:advance()
    local name = nil
    if self:accept_punc('(') then
      name = self:expect_ident()
      self:expect_punc(')')
    end
    emit(f, Op.PUSH_SCOPE)
    if name then
      emit(f, Op.CATCH_STORE, str_const(f, name))
    else
      emit(f, Op.POP)
    end
    self:parse_block()
    emit(f, Op.POP_SCOPE)
  end
  if self:is_kw('finally') then
    self:advance()
    self:parse_block()
  end
  patch(f, jend, here(f))
end

function Compiler:parse_switch()
  local f = self.f
  self:expect_kw('switch')
  self:expect_punc('(')
  self:parse_expression()
  self:expect_punc(')')
  local disc = self:temp_var()
  emit(f, Op.SET_VAR, disc, Op.POP)
  self:expect_punc('{')
  local loop = { breaks = {}, continues = {}, is_loop = false }
  f.loops[#f.loops + 1] = loop
  local default_pos, last_fail, fallthrough = nil, nil, nil
  while not self:is_punc('}') and self.lx.type ~= 'eof' do
    if self:is_kw('case') then
      self:advance()
      local check_pos = here(f)
      if last_fail then
        patch(f, last_fail, check_pos)
      end
      emit(f, Op.GET_VAR, disc)
      self:parse_expression()
      emit(f, Op.SEQ)
      local jtrue = emit_jump(f, Op.JTRUE)
      last_fail = emit_jump(f, Op.JUMP)
      self:expect_punc(':')
      local body_start = here(f)
      patch(f, jtrue, body_start)
      if fallthrough then
        patch(f, fallthrough, body_start)
        fallthrough = nil
      end
      while not (self:is_kw('case') or self:is_kw('default') or self:is_punc('}')) do
        self:parse_statement()
      end
      fallthrough = emit_jump(f, Op.JUMP)
    elseif self:is_kw('default') then
      self:advance()
      self:expect_punc(':')
      local body_start = here(f)
      if fallthrough then
        patch(f, fallthrough, body_start)
        fallthrough = nil
      end
      default_pos = default_pos or body_start
      while not (self:is_kw('case') or self:is_kw('default') or self:is_punc('}')) do
        self:parse_statement()
      end
      fallthrough = emit_jump(f, Op.JUMP)
    else
      self:fail('expected case or default')
    end
  end
  self:expect_punc('}')
  local end_pc = here(f)
  if last_fail then
    patch(f, last_fail, default_pos or end_pc)
  end
  if fallthrough then
    patch(f, fallthrough, end_pc)
  end
  for _, pos in ipairs(loop.breaks) do
    patch(f, pos, end_pc)
  end
  table.remove(f.loops)
end

function Compiler:finish_function(f)
  emit(f, Op.PUSH_UNDEF, Op.RETURN)
  local prologue = {}
  local function pe(...)
    local args = { ... }
    for i = 1, #args do
      prologue[#prologue + 1] = args[i]
    end
  end
  for _, decl in ipairs(f.hoisted) do
    pe(Op.MAKE_FUNCTION, decl.const_idx)
    pe(Op.SET_VAR, str_const(f, decl.name))
    pe(Op.POP)
  end
  local shift = #prologue
  if shift > 0 then
    for _, pos in ipairs(f.jumps) do
      f.code[pos] = f.code[pos] + shift
    end
    local code = {}
    for i = 1, #prologue do
      code[i] = prologue[i]
    end
    for i = 1, #f.code do
      code[i + shift] = f.code[i]
    end
    f.code = code
  end
  return {
    code = f.code,
    consts = f.consts,
    vars = f.vars,
    params = f.params,
    name = f.name,
    is_global = f.is_global,
  }
end

function Compiler.compile(source)
  local self = Compiler.new(source)
  local root = new_func(nil, '<script>', {}, true)
  root.loops = {}
  self.f = root
  self:advance()
  while self.lx.type ~= 'eof' do
    self:parse_statement()
  end
  return self:finish_function(root)
end

if package and package.loaded then
  package.loaded['src/js/compiler.lua'] = Compiler
end

return Compiler
