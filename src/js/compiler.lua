-- Single-pass JavaScript to flat bytecode compiler (ES5-like subset).
local Lexer = dofile('src/js/lexer.lua')
local Op = dofile('src/js/opcodes.lua')

local Compiler = {}
Compiler.__index = Compiler

local BINARY = {
  ['??'] = { 0, Op.JNULLISH, 'nullish' },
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
    is_module = false,
    imports = {},
    loops = {},
    scope_depth = 0,
    class_ctx = nil,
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

local function emit_jump_to(f, op, target)
  local pos = emit_jump(f, op)
  f.code[pos] = target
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

function Compiler.new_lexer(lexer)
  return setmetatable({ lx = lexer, f = nil, root = nil }, Compiler)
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

function Compiler:new_temp_name()
  local f = self.f
  f.temp = f.temp + 1
  local name = '$t' .. tostring(f.temp)
  add_var(f, name)
  return name
end

function Compiler:temp_var()
  return str_const(self.f, self:new_temp_name())
end

local function save_lex(lx)
  return lx.pos, lx.line, lx.type, lx.value, lx.flags, lx.regex_ok
end

local function restore_lex(lx, pos, line, typ, val, flags, regex_ok)
  lx.pos, lx.line, lx.type, lx.value, lx.flags, lx.regex_ok = pos, line, typ, val, flags, regex_ok
end

function Compiler:push_scope()
  emit(self.f, Op.PUSH_SCOPE)
  self.f.scope_depth = self.f.scope_depth + 1
end

function Compiler:pop_scope()
  emit(self.f, Op.POP_SCOPE)
  self.f.scope_depth = self.f.scope_depth - 1
end

function Compiler:pop_scopes(target)
  local f = self.f
  local n = f.scope_depth - target
  for _ = 1, n do
    emit(f, Op.POP_SCOPE)
  end
end

local function skip_quoted(s, i, n, quote)
  i = i + 1
  while i <= n do
    local c = s:sub(i, i)
    if c == '\\' then
      i = i + 2
    elseif c == quote then
      return i + 1
    else
      i = i + 1
    end
  end
  return i
end

function Compiler:raw_after_paren_is_arrow()
  local lx = self.lx
  local s, n = lx.src, lx.len
  local i, depth = lx.pos, 1
  while i <= n do
    local c = s:sub(i, i)
    if c == '"' or c == "'" then
      i = skip_quoted(s, i, n, c)
    elseif c == '`' then
      i = skip_quoted(s, i, n, '`')
    elseif c == '/' and s:sub(i + 1, i + 1) == '/' then
      local nl = s:find('\n', i + 2, true)
      i = nl or (n + 1)
    elseif c == '/' and s:sub(i + 1, i + 1) == '*' then
      local close = s:find('*/', i + 2, true)
      i = close and (close + 2) or (n + 1)
    elseif c == '(' then
      depth = depth + 1
      i = i + 1
    elseif c == ')' then
      depth = depth - 1
      i = i + 1
      if depth == 0 then
        while i <= n and s:sub(i, i):match('%s') do
          i = i + 1
        end
        return s:sub(i, i + 1) == '=>'
      end
    else
      i = i + 1
    end
  end
  return false
end

function Compiler:args_have_spread()
  local lx = self.lx
  local s, n = lx.src, lx.len
  local i, p, b, c = lx.pos, 1, 0, 0
  while i <= n do
    local ch = s:sub(i, i)
    if ch == '"' or ch == "'" then
      i = skip_quoted(s, i, n, ch)
    elseif ch == '`' then
      i = skip_quoted(s, i, n, '`')
    elseif ch == '/' and s:sub(i + 1, i + 1) == '/' then
      local nl = s:find('\n', i + 2, true)
      i = nl or (n + 1)
    elseif ch == '/' and s:sub(i + 1, i + 1) == '*' then
      local close = s:find('*/', i + 2, true)
      i = close and (close + 2) or (n + 1)
    elseif p == 1 and b == 0 and c == 0 and s:sub(i, i + 2) == '...' then
      return true
    elseif ch == '(' then
      p = p + 1
      i = i + 1
    elseif ch == ')' then
      p = p - 1
      if p == 0 then
        return false
      end
      i = i + 1
    elseif ch == '[' then
      b = b + 1
      i = i + 1
    elseif ch == ']' then
      b = math.max(0, b - 1)
      i = i + 1
    elseif ch == '{' then
      c = c + 1
      i = i + 1
    elseif ch == '}' then
      c = math.max(0, c - 1)
      i = i + 1
    else
      i = i + 1
    end
  end
  return false
end

function Compiler:looks_like_arrow()
  if self.lx.type == 'ident' then
    local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
    self:advance()
    local ok = self:is_punc('=>')
    restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
    return ok
  elseif self:is_punc('(') then
    return self:raw_after_paren_is_arrow()
  end
  return false
end

function Compiler:async_function_ahead()
  if not (self.lx.type == 'ident' and self.lx.value == 'async') then
    return false
  end
  local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
  self:advance()
  local ok = self:is_kw('function')
  restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
  return ok
end

function Compiler:async_arrow_ahead()
  if not (self.lx.type == 'ident' and self.lx.value == 'async') then
    return false
  end
  local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
  self:advance()
  local ok = self:looks_like_arrow()
  restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
  return ok
end

function Compiler:parse_template_literal()
  local f = self.f
  emit(f, Op.PUSH_STR, str_const(f, ''))
  local text, more = self.lx:template_chunk()
  if text ~= '' then
    emit(f, Op.PUSH_STR, str_const(f, text), Op.ADD)
  end
  while more do
    self:advance()
    self:parse_expression()
    emit(f, Op.ADD)
    if not self:is_punc('}') then
      self:fail('expected } in template literal')
    end
    text, more = self.lx:template_chunk()
    if text ~= '' then
      emit(f, Op.PUSH_STR, str_const(f, text), Op.ADD)
    end
  end
  self.lx.regex_ok = false
  self:advance()
end

function Compiler:skip_template_tokens()
  while true do
    local _, more = self.lx:template_chunk()
    if not more then
      break
    end
    self:advance()
    local depth = 1
    while depth > 0 do
      if self.lx.type == 'eof' then
        self:fail('unterminated template literal')
      end
      if self.lx.type == 'tmpl' then
        self:skip_template_tokens()
      else
        if self:is_punc('{') then
          depth = depth + 1
        elseif self:is_punc('}') then
          depth = depth - 1
        end
        if depth > 0 then
          self:advance()
        end
      end
    end
  end
  self.lx.regex_ok = false
  self:advance()
end

function Compiler:skip_default_expr()
  local depth = 0
  while self.lx.type ~= 'eof' do
    if self.lx.type == 'tmpl' then
      self:skip_template_tokens()
    else
      local t, v = self.lx.type, self.lx.value
      if t == 'punc' then
        if v == '(' or v == '[' or v == '{' then
          depth = depth + 1
        elseif v == ')' or v == ']' or v == '}' then
          if depth == 0 then
            return
          end
          depth = depth - 1
        elseif v == ',' and depth == 0 then
          return
        end
      end
      self:advance()
    end
  end
end

function Compiler:skip_pattern()
  if self:is_punc('[') then
    self:advance()
    while not self:is_punc(']') do
      if self.lx.type == 'eof' then
        self:fail('unterminated array pattern')
      end
      if not self:accept_punc(',') then
        if self:accept_punc('...') then
          self:skip_pattern()
        else
          self:skip_pattern()
          if self:accept_punc('=') then
            self:skip_default_expr()
          end
        end
        if not self:accept_punc(',') and not self:is_punc(']') then
          self:fail('bad array pattern')
        end
      end
    end
    self:expect_punc(']')
  elseif self:is_punc('{') then
    self:advance()
    while not self:is_punc('}') do
      if self.lx.type == 'eof' then
        self:fail('unterminated object pattern')
      end
      if self:accept_punc('...') then
        self:skip_pattern()
      else
        local key_type = self.lx.type
        if key_type == 'ident' or key_type == 'kw' or key_type == 'str' or key_type == 'num' then
          self:advance()
        else
          self:fail('bad object pattern key')
        end
        if self:accept_punc(':') then
          self:skip_pattern()
        end
        if self:accept_punc('=') then
          self:skip_default_expr()
        end
      end
      if not self:accept_punc(',') and not self:is_punc('}') then
        self:fail('bad object pattern')
      end
    end
    self:expect_punc('}')
  else
    self:expect_ident()
  end
end

function Compiler:apply_pattern_default()
  if self:accept_punc('=') then
    local f = self.f
    emit(f, Op.DUP, Op.PUSH_UNDEF, Op.SEQ)
    local j = emit_jump(f, Op.JFALSE)
    emit(f, Op.POP)
    self:parse_assignment()
    patch(f, j, here(f))
  end
end

function Compiler:emit_bind_ident(name, mode)
  local f = self.f
  if mode == 'var' then
    add_var(f, name)
    emit(f, Op.SET_VAR, self:var_ref(name), Op.POP)
  elseif mode == 'let' then
    emit(f, Op.DECL_VAR, self:var_ref(name), Op.POP)
  elseif mode == 'const' then
    emit(f, Op.DECL_CONST, self:var_ref(name), Op.POP)
  else
    emit(f, Op.SET_VAR, self:var_ref(name), Op.POP)
  end
end

function Compiler:parse_pattern_bind(mode)
  local f = self.f
  if self:is_punc('[') then
    self:advance()
    local index = 0
    while not self:is_punc(']') do
      if self.lx.type == 'eof' then
        self:fail('unterminated array pattern')
      end
      if self:accept_punc(',') then
        index = index + 1
      elseif self:accept_punc('...') then
        emit(f, Op.DUP, Op.PUSH_NUM, index, Op.ARRAY_REST)
        self:parse_pattern_bind(mode)
        self:accept_punc(',')
        break
      else
        emit(f, Op.DUP, Op.PUSH_NUM, index, Op.GET_PROP)
        self:parse_pattern_bind(mode)
        index = index + 1
        if self:accept_punc(',') then
          if self:is_punc(']') then
            break
          end
        else
          break
        end
      end
    end
    self:expect_punc(']')
    emit(f, Op.POP)
  elseif self:is_punc('{') then
    self:advance()
    while not self:is_punc('}') do
      if self.lx.type == 'eof' then
        self:fail('unterminated object pattern')
      end
      if self:accept_punc('...') then
        self:fail('object rest is not supported')
      end
      local key_is_ident = self.lx.type == 'ident'
      local key
      if self.lx.type == 'ident' or self.lx.type == 'kw' or self.lx.type == 'str' then
        key = self.lx.value
        self:advance()
      elseif self.lx.type == 'num' then
        key = tostring(self.lx.value)
        self:advance()
      else
        self:fail('bad object pattern key')
      end
      if self:accept_punc(':') then
        emit(f, Op.DUP, Op.PUSH_STR, str_const(f, key), Op.GET_PROP)
        self:parse_pattern_bind(mode)
      else
        if not key_is_ident then
          self:fail('bad shorthand pattern')
        end
        emit(f, Op.DUP, Op.PUSH_STR, str_const(f, key), Op.GET_PROP)
        self:apply_pattern_default()
        self:emit_bind_ident(key, mode)
      end
      if self:accept_punc(',') then
        if self:is_punc('}') then
          break
        end
      else
        break
      end
    end
    self:expect_punc('}')
    emit(f, Op.POP)
  else
    local name = self:expect_ident()
    self:apply_pattern_default()
    self:emit_bind_ident(name, mode)
  end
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
  local f = self.f
  local spread = self:args_have_spread()
  self:expect_punc('(')
  if spread then
    emit(f, Op.NEW_ARRAY)
    if not self:is_punc(')') then
      while true do
        if self:accept_punc('...') then
          self:parse_assignment()
          emit(f, Op.ARRAY_SPREAD)
        else
          emit(f, Op.DUP, Op.DUP, Op.PUSH_STR, str_const(f, 'length'), Op.GET_PROP)
          self:parse_assignment()
          emit(f, Op.SET_PROP, Op.POP)
        end
        if not self:accept_punc(',') then
          break
        end
        if self:is_punc(')') then
          break
        end
      end
    end
    self:expect_punc(')')
    return -1
  end
  local argc = 0
  if not self:is_punc(')') then
    while true do
      self:parse_assignment()
      argc = argc + 1
      if not self:accept_punc(',') then
        break
      end
      if self:is_punc(')') then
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
      if argc < 0 then
        emit(f, Op.CALL_SPREAD)
      else
        emit(f, Op.CALL, argc)
      end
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

function Compiler:parse_params(child)
  local f = self.f
  if self:is_punc(')') then
    child.length = 0
    return
  end
  local function synthetic_param()
    child.temp = child.temp + 1
    local synth = '$arg' .. tostring(child.temp)
    child.params[#child.params + 1] = synth
    if child.length == nil then
      child.length = #child.params
    end
    return synth
  end
  while true do
    if self:accept_punc('...') then
      local synth
      if self:is_punc('[') or self:is_punc('{') then
        synth = synthetic_param()
        add_var(child, synth)
        child.rest_name = synth
        child.rest_index = #child.params
        emit(f, Op.GET_VAR, self:var_ref(synth))
        self:parse_pattern_bind('var')
      else
        synth = self:expect_ident()
        child.rest_name = synth
        child.rest_index = #child.params + 1
        add_var(child, synth)
      end
      if child.length == nil then
        child.length = #child.params
      end
      break
    end
    if self:is_punc('[') or self:is_punc('{') then
      local synth = synthetic_param()
      local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
      self:skip_pattern()
      if self:accept_punc('=') then
        if child.length == #child.params then
          child.length = child.length - 1
        end
        emit(f, Op.GET_VAR, self:var_ref(synth), Op.DUP, Op.PUSH_UNDEF, Op.SEQ)
        local j = emit_jump(f, Op.JFALSE)
        emit(f, Op.POP)
        self:parse_assignment()
        patch(f, j, here(f))
      else
        emit(f, Op.GET_VAR, self:var_ref(synth))
      end
      local p1, l1, t1, v1, fl1, ro1 = save_lex(self.lx)
      restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
      self:parse_pattern_bind('var')
      restore_lex(self.lx, p1, l1, t1, v1, fl1, ro1)
    else
      local name = self:expect_ident()
      child.params[#child.params + 1] = name
      if child.length == nil then
        child.length = #child.params
      end
      if self:accept_punc('=') then
        if child.length == #child.params then
          child.length = child.length - 1
        end
        emit(f, Op.GET_VAR, self:var_ref(name), Op.PUSH_UNDEF, Op.SEQ)
        local j = emit_jump(f, Op.JFALSE)
        self:parse_assignment()
        emit(f, Op.SET_VAR, self:var_ref(name), Op.POP)
        patch(f, j, here(f))
      end
    end
    if not self:accept_punc(',') then
      break
    end
    if self:is_punc(')') then
      break
    end
  end
  if child.length == nil then
    child.length = #child.params
  end
end

function Compiler:parse_body_statements()
  self:expect_punc('{')
  while not self:is_punc('}') and self.lx.type ~= 'eof' do
    self:parse_statement()
  end
  self:expect_punc('}')
end

function Compiler:parse_method_chunk(name, class_ctx, is_async)
  local parent = self.f
  local child = new_func(parent, name or '', {}, false)
  child.class_ctx = class_ctx
  child.is_async = is_async == true
  self.f = child
  self:expect_punc('(')
  if not self:is_punc(')') then
    self:parse_params(child)
  end
  self:expect_punc(')')
  self:parse_body_statements()
  self.f = parent
  return self:finish_function(child)
end

function Compiler:is_word(value)
  return self.lx.type == 'ident' and self.lx.value == value
end

function Compiler:expect_word(value)
  if not self:is_word(value) then
    self:fail("expected '" .. value .. "'")
  end
  self:advance()
end

function Compiler:emit_import(spec)
  local f = self.f
  f.imports[#f.imports + 1] = spec
  emit(
    f,
    Op.GET_VAR,
    str_const(f, '__module_import'),
    Op.PUSH_UNDEF,
    Op.PUSH_STR,
    str_const(f, spec),
    Op.CALL,
    1
  )
end

function Compiler:emit_export_value(name, value_fn)
  local f = self.f
  emit(f, Op.GET_VAR, str_const(f, '__module_export'), Op.PUSH_UNDEF, Op.PUSH_STR, str_const(f, name))
  value_fn()
  emit(f, Op.CALL, 2, Op.POP)
end

function Compiler:emit_export_name(name, exported)
  self:emit_export_value(exported, function()
    emit(self.f, Op.GET_VAR, self:var_ref(name))
  end)
end

function Compiler:parse_import()
  local f = self.f
  if not f.is_module or f.parent ~= nil then
    self:fail('import is only valid at module top level')
  end
  self:advance()
  if self.lx.type == 'str' then
    local spec = self.lx.value
    self:advance()
    self:emit_import(spec)
    emit(f, Op.POP)
    self:accept_punc(';')
    return
  end
  local default_name, namespace_name, named = nil, nil, {}
  if self.lx.type == 'ident' then
    default_name = self:expect_ident()
    if not self:accept_punc(',') then
      default_name = default_name
    end
  end
  if self:accept_punc('*') then
    self:expect_word('as')
    namespace_name = self:expect_ident()
  elseif self:accept_punc('{') then
    while not self:is_punc('}') and self.lx.type ~= 'eof' do
      local imported
      if self.lx.type == 'ident' or self.lx.type == 'kw' then
        imported = self.lx.value
        self:advance()
      else
        self:fail('expected import name')
      end
      local local_name = imported
      if self:is_word('as') then
        self:advance()
        local_name = self:expect_ident()
      end
      named[#named + 1] = { imported = imported, local_name = local_name }
      if not self:accept_punc(',') then
        break
      end
    end
    self:expect_punc('}')
  end
  self:expect_word('from')
  if self.lx.type ~= 'str' then
    self:fail('expected module specifier')
  end
  local spec = self.lx.value
  self:advance()
  self:accept_punc(';')
  self:emit_import(spec)
  if namespace_name then
    emit(f, Op.DUP, Op.DECL_VAR, self:var_ref(namespace_name), Op.POP)
  end
  if default_name then
    emit(
      f,
      Op.DUP,
      Op.PUSH_STR,
      str_const(f, 'default'),
      Op.GET_PROP,
      Op.DECL_VAR,
      self:var_ref(default_name),
      Op.POP
    )
  end
  for _, binding in ipairs(named) do
    emit(
      f,
      Op.DUP,
      Op.PUSH_STR,
      str_const(f, binding.imported),
      Op.GET_PROP,
      Op.DECL_VAR,
      self:var_ref(binding.local_name),
      Op.POP
    )
  end
  emit(f, Op.POP)
end

function Compiler:parse_function_declaration(is_async)
  local f = self.f
  self:expect_kw('function')
  local name = self:expect_ident()
  add_var(f, name)
  local child = new_func(f, name, {}, false)
  child.is_async = is_async == true
  self.f = child
  self:expect_punc('(')
  if not self:is_punc(')') then
    self:parse_params(child)
  end
  self:expect_punc(')')
  self:parse_body_statements()
  self.f = f
  local chunk = self:finish_function(child)
  local idx = add_const(f, chunk)
  f.hoisted[#f.hoisted + 1] = { name = name, const_idx = idx }
  return name
end

function Compiler:parse_export()
  local f = self.f
  if not f.is_module or f.parent ~= nil then
    self:fail('export is only valid at module top level')
  end
  self:advance()
  if self:accept_kw('default') then
    if self:is_kw('function') or self:async_function_ahead() then
      local is_async = self:async_function_ahead()
      if is_async then
        self:advance()
      end
      self:emit_export_value('default', function()
        self:parse_function_expr(is_async)
      end)
    elseif self:is_kw('class') then
      self:emit_export_value('default', function()
        self:parse_class(false)
      end)
    else
      self:emit_export_value('default', function()
        self:parse_assignment()
      end)
    end
    self:accept_punc(';')
    return
  end
  if self:is_kw('var') or self:is_kw('let') or self:is_kw('const') then
    local names = self:parse_var_decl(false)
    for _, name in ipairs(names) do
      self:emit_export_name(name, name)
    end
    return
  end
  if self:is_kw('function') or self:async_function_ahead() then
    local is_async = self:async_function_ahead()
    if is_async then
      self:advance()
    end
    local name = self:parse_function_declaration(is_async)
    self:emit_export_name(name, name)
    return
  end
  if self:is_kw('class') then
    local name = self:parse_class(true)
    if name then
      self:emit_export_name(name, name)
    end
    return
  end
  if self:accept_punc('{') then
    local bindings = {}
    while not self:is_punc('}') and self.lx.type ~= 'eof' do
      local local_name
      if self.lx.type == 'ident' or self.lx.type == 'kw' then
        local_name = self.lx.value
        self:advance()
      else
        self:fail('expected export name')
      end
      local exported = local_name
      if self:is_word('as') then
        self:advance()
        if self.lx.type == 'ident' or self.lx.type == 'kw' then
          exported = self.lx.value
          self:advance()
        else
          self:fail('expected export alias')
        end
      end
      bindings[#bindings + 1] = { local_name = local_name, exported = exported }
      if not self:accept_punc(',') then
        break
      end
    end
    self:expect_punc('}')
    if self:is_word('from') then
      self:advance()
      if self.lx.type ~= 'str' then
        self:fail('expected module specifier')
      end
      local spec = self.lx.value
      self:advance()
      self:emit_import(spec)
      local tmp = self:temp_var()
      emit(f, Op.SET_VAR, tmp, Op.POP)
      for _, binding in ipairs(bindings) do
        self:emit_export_value(binding.exported, function()
          emit(f, Op.GET_VAR, tmp, Op.PUSH_STR, str_const(f, binding.local_name), Op.GET_PROP)
        end)
      end
    else
      for _, binding in ipairs(bindings) do
        self:emit_export_name(binding.local_name, binding.exported)
      end
    end
    self:accept_punc(';')
    return
  end
  if self:accept_punc('*') then
    self:expect_word('from')
    if self.lx.type ~= 'str' then
      self:fail('expected module specifier')
    end
    local spec = self.lx.value
    self:advance()
    self:emit_import(spec)
    local tmp = self:temp_var()
    emit(f, Op.SET_VAR, tmp, Op.POP)
    emit(
      f,
      Op.GET_VAR,
      str_const(f, '__module_export_all'),
      Op.PUSH_UNDEF,
      Op.GET_VAR,
      tmp,
      Op.CALL,
      1,
      Op.POP
    )
    self:accept_punc(';')
    return
  end
  self:fail('invalid export declaration')
end

function Compiler:parse_arrow(is_async)
  local parent = self.f
  local child = new_func(parent, '', {}, false)
  child.is_arrow = true
  child.is_async = is_async == true
  child.class_ctx = parent.class_ctx
  self.f = child
  if self.lx.type == 'ident' then
    local name = self:expect_ident()
    child.params[1] = name
    child.length = 1
  else
    self:expect_punc('(')
    self:parse_params(child)
    self:expect_punc(')')
  end
  self:expect_punc('=>')
  if self:is_punc('{') then
    self:parse_body_statements()
  else
    self:parse_assignment()
    emit(child, Op.RETURN)
  end
  self.f = parent
  local chunk = self:finish_function(child)
  local idx = add_const(parent, chunk)
  emit(parent, Op.MAKE_FUNCTION, idx)
end

function Compiler:parse_pattern_assignment()
  local f = self.f
  local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
  self:skip_pattern()
  if not (self.lx.type == 'punc' and self.lx.value == '=') then
    self:fail('invalid pattern assignment')
  end
  self:advance()
  self:parse_assignment()
  local p1, l1, t1, v1, fl1, ro1 = save_lex(self.lx)
  restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
  self:parse_pattern_bind('assign')
  self:expect_punc('=')
  restore_lex(self.lx, p1, l1, t1, v1, fl1, ro1)
  local _ = f
end

function Compiler:parse_assignment()
  if self:looks_like_arrow() then
    self:parse_arrow()
    return
  end
  local c0, j0, p0, l0, t0, v0, fl0, ro0 = self:snapshot()
  self:parse_conditional()
  if self.lx.type == 'punc' and ASSIGN_OPS[self.lx.value] then
    local op = self.lx.value
    self:restore(c0, j0, p0, l0, t0, v0, fl0, ro0)
    if (self:is_punc('[') or self:is_punc('{')) and op == '=' then
      self:parse_pattern_assignment()
      return
    end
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
  self:parse_binary(0)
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
    elseif kind == 'nullish' then
      emit(f, Op.DUP)
      local jnull = emit_jump(f, Op.JNULLISH)
      local jend = emit_jump(f, Op.JUMP)
      patch(f, jnull, here(f))
      emit(f, Op.POP)
      self:parse_binary(prec + 1)
      patch(f, jend, here(f))
    else
      local next_prec = op == '**' and prec or prec + 1
      self:parse_binary(next_prec)
      emit(f, opcode)
    end
  end
end

function Compiler:parse_unary()
  local f = self.f
  if self:async_function_ahead() then
    self:advance()
    self:parse_function_expr(true)
    return
  end
  if self:async_arrow_ahead() then
    self:advance()
    self:parse_arrow(true)
    return
  end
  if self:is_kw('await') then
    if not f.is_async then
      self:fail('await is only valid in async functions')
    end
    self:advance()
    self:parse_unary()
    emit(f, Op.AWAIT)
    return
  end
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
  local opt_ends = {}
  if self:is_kw('new') then
    self:parse_new_expr()
  else
    self:parse_primary_core()
  end
  local function property_tail()
    if self:is_punc('(') then
      emit(f, Op.SWAP)
      local argc = self:parse_args()
      if argc < 0 then
        emit(f, Op.CALL_SPREAD)
      else
        emit(f, Op.CALL, argc)
      end
    else
      emit(f, Op.SWAP, Op.POP)
    end
  end
  local function normal_property()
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
    property_tail()
  end
  while true do
    if self:is_punc('.') or self:is_punc('[') then
      normal_property()
    elseif self:is_punc('?.') then
      self:advance()
      emit(f, Op.DUP)
      local jnull = emit_jump(f, Op.JNULLISH)
      local jok = emit_jump(f, Op.JUMP)
      patch(f, jnull, here(f))
      emit(f, Op.POP, Op.PUSH_UNDEF)
      opt_ends[#opt_ends + 1] = emit_jump(f, Op.JUMP)
      patch(f, jok, here(f))
      if self:is_punc('(') then
        emit(f, Op.PUSH_UNDEF)
        local argc = self:parse_args()
        if argc < 0 then
          emit(f, Op.CALL_SPREAD)
        else
          emit(f, Op.CALL, argc)
        end
      elseif self:is_punc('[') then
        emit(f, Op.DUP)
        self:expect_punc('[')
        self:parse_expression()
        self:expect_punc(']')
        emit(f, Op.GET_PROP)
        property_tail()
      else
        local name = self:prop_name()
        emit(f, Op.DUP, Op.PUSH_STR, str_const(f, name), Op.GET_PROP)
        property_tail()
      end
    elseif self:is_punc('(') then
      emit(f, Op.PUSH_UNDEF)
      local argc = self:parse_args()
      if argc < 0 then
        emit(f, Op.CALL_SPREAD)
      else
        emit(f, Op.CALL, argc)
      end
    else
      break
    end
  end
  for _, pos in ipairs(opt_ends) do
    patch(f, pos, here(f))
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
  if self:is_punc('(') then
    local argc = self:parse_args()
    if argc < 0 then
      emit(f, Op.NEW_SPREAD)
    else
      emit(f, Op.NEW, argc)
    end
  else
    emit(f, Op.NEW, 0)
  end
end

function Compiler:parse_function_expr(is_async)
  local f = self.f
  self:expect_kw('function')
  local name = ''
  if self.lx.type == 'ident' then
    name = self.lx.value
    self:advance()
  end
  local child = new_func(f, name, {}, false)
  child.is_async = is_async == true
  self.f = child
  self:expect_punc('(')
  if not self:is_punc(')') then
    self:parse_params(child)
  end
  self:expect_punc(')')
  self:parse_body_statements()
  self.f = f
  local chunk = self:finish_function(child)
  local idx = add_const(f, chunk)
  emit(f, Op.MAKE_FUNCTION, idx)
end

function Compiler:parse_super()
  local ctx = self.f.class_ctx
  if not ctx or not ctx.super_name then
    self:fail('super is only valid in a derived class')
  end
  self:advance()
  local f = self.f
  local super_name = ctx.super_name
  if self:is_punc('(') then
    emit(f, Op.GET_VAR, self:var_ref(super_name), Op.GET_THIS)
    local argc = self:parse_args()
    emit(f, Op.CALL_SUPER, argc)
    emit(f, Op.POP, Op.GET_THIS)
  elseif self:accept_punc('.') then
    local name = self:prop_name()
    if ctx.is_static then
      emit(f, Op.GET_VAR, self:var_ref(super_name))
    else
      emit(f, Op.GET_VAR, self:var_ref(super_name), Op.PUSH_STR, str_const(f, 'prototype'), Op.GET_PROP)
    end
    emit(f, Op.PUSH_STR, str_const(f, name), Op.GET_THIS, Op.GET_PROP_RECEIVER)
    if self:is_punc('(') then
      emit(f, Op.GET_THIS)
      local argc = self:parse_args()
      if argc < 0 then
        emit(f, Op.CALL_SPREAD)
      else
        emit(f, Op.CALL, argc)
      end
    end
  elseif self:accept_punc('[') then
    if ctx.is_static then
      emit(f, Op.GET_VAR, self:var_ref(super_name))
    else
      emit(f, Op.GET_VAR, self:var_ref(super_name), Op.PUSH_STR, str_const(f, 'prototype'), Op.GET_PROP)
    end
    self:parse_expression()
    self:expect_punc(']')
    emit(f, Op.GET_THIS, Op.GET_PROP_RECEIVER)
    if self:is_punc('(') then
      emit(f, Op.GET_THIS)
      local argc = self:parse_args()
      if argc < 0 then
        emit(f, Op.CALL_SPREAD)
      else
        emit(f, Op.CALL, argc)
      end
    end
  else
    self:fail('bad super expression')
  end
end

function Compiler:parse_primary_core()
  local f, lx = self.f, self.lx
  if lx.type == 'num' then
    emit(f, Op.PUSH_NUM, lx.value)
    self:advance()
  elseif lx.type == 'str' then
    emit(f, Op.PUSH_STR, str_const(f, lx.value))
    self:advance()
  elseif lx.type == 'tmpl' then
    self:parse_template_literal()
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
  elseif self:is_kw('class') then
    self:parse_class(false)
  elseif self:is_kw('super') then
    self:parse_super()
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
  if not self:is_punc(']') then
    while true do
      if self:accept_punc('...') then
        self:parse_assignment()
        emit(f, Op.ARRAY_SPREAD)
      elseif self:is_punc(',') then
        emit(
          f,
          Op.DUP,
          Op.PUSH_STR,
          str_const(f, 'length'),
          Op.GET_PROP_KEEP,
          Op.PUSH_NUM,
          1,
          Op.ADD,
          Op.SET_PROP,
          Op.POP
        )
      else
        emit(f, Op.DUP, Op.DUP, Op.PUSH_STR, str_const(f, 'length'), Op.GET_PROP)
        self:parse_assignment()
        emit(f, Op.SET_PROP, Op.POP)
      end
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
      if self:accept_punc('...') then
        self:parse_assignment()
        emit(f, Op.OBJECT_SPREAD)
      else
        local key, key_type, computed = nil, nil, false
        if self:accept_punc('[') then
          computed = true
          self:parse_expression()
          self:expect_punc(']')
        else
          if self.lx.type == 'ident' or self.lx.type == 'kw' or self.lx.type == 'str' then
            key = self.lx.value
            key_type = self.lx.type
            self:advance()
          elseif self.lx.type == 'num' then
            key = tostring(self.lx.value)
            key_type = 'num'
            self:advance()
          else
            self:fail('bad object literal key')
          end
        end
        local accessor = nil
        if not computed and key_type == 'ident' and (key == 'get' or key == 'set') then
          local nxt = self.lx.type
          if nxt == 'ident' or nxt == 'kw' or nxt == 'str' or nxt == 'num' then
            accessor = key
            key = self:prop_name()
            key_type = 'accessor'
          end
        end
        if accessor then
          local chunk = self:parse_method_chunk(accessor .. ' ' .. key, nil)
          local idx = add_const(f, chunk)
          emit(f, Op.PUSH_STR, str_const(f, key), Op.MAKE_FUNCTION, idx)
          if accessor == 'get' then
            emit(f, Op.INIT_GETTER)
          else
            emit(f, Op.INIT_SETTER)
          end
        elseif self:is_punc('(') then
          local chunk = self:parse_method_chunk(key or '', nil)
          local idx = add_const(f, chunk)
          if computed then
            emit(f, Op.MAKE_FUNCTION, idx, Op.INIT_PROP)
          else
            emit(f, Op.PUSH_STR, str_const(f, key), Op.MAKE_FUNCTION, idx, Op.INIT_PROP)
          end
        else
          if self:accept_punc(':') then
            if not computed then
              emit(f, Op.PUSH_STR, str_const(f, key))
            end
            self:parse_assignment()
            emit(f, Op.INIT_PROP)
          else
            if computed or key_type ~= 'ident' then
              self:fail('bad object shorthand')
            end
            emit(f, Op.PUSH_STR, str_const(f, key), Op.GET_VAR, self:var_ref(key), Op.INIT_PROP)
          end
        end
      end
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
    if self:is_punc('[') or self:is_punc('{') then
      local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
      self:skip_pattern()
      if not (self.lx.type == 'punc' and self.lx.value == '=') then
        self:fail('destructuring declaration requires initializer')
      end
      self:advance()
      self:parse_assignment()
      local p1, l1, t1, v1, fl1, ro1 = save_lex(self.lx)
      restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
      self:parse_pattern_bind(kind)
      if not (self.lx.type == 'punc' and self.lx.value == '=') then
        self:fail('bad destructuring declaration')
      end
      self:advance()
      restore_lex(self.lx, p1, l1, t1, v1, fl1, ro1)
    else
      local name = self:expect_ident()
      names[#names + 1] = name
      if kind == 'var' then
        add_var(f, name)
      end
      if self:accept_punc('=') then
        self:parse_assignment()
        if kind == 'var' then
          emit(f, Op.SET_VAR, self:var_ref(name), Op.POP)
        elseif kind == 'const' then
          emit(f, Op.DECL_CONST, self:var_ref(name), Op.POP)
        else
          emit(f, Op.DECL_VAR, self:var_ref(name), Op.POP)
        end
      elseif kind ~= 'var' then
        if kind == 'const' then
          self:fail('const declaration requires initializer')
        end
        emit(f, Op.PUSH_UNDEF, Op.DECL_VAR, self:var_ref(name), Op.POP)
      end
    end
    if not self:accept_punc(',') then
      break
    end
  end
  if not no_semi then
    self:accept_punc(';')
  end
  return names
end

function Compiler:parse_block()
  self:expect_punc('{')
  self:push_scope()
  while not self:is_punc('}') and self.lx.type ~= 'eof' do
    self:parse_statement()
  end
  self:expect_punc('}')
  self:pop_scope()
end

function Compiler:parse_statement()
  local f = self.f
  if self:is_punc('{') then
    self:parse_block()
  elseif self:is_punc(';') then
    self:advance()
  elseif self:is_word('import') and f.is_module then
    self:parse_import()
  elseif self:is_word('export') and f.is_module then
    self:parse_export()
  elseif self:is_kw('var') or self:is_kw('let') or self:is_kw('const') then
    self:parse_var_decl(false)
  elseif self:is_kw('function') or self:async_function_ahead() then
    local is_async = self:async_function_ahead()
    if is_async then
      self:advance()
    end
    self:parse_function_declaration(is_async)
  elseif self:is_kw('class') then
    self:parse_class(true)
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
    local depth = f.scope_depth
    f.loops[#f.loops + 1] = {
      breaks = {},
      continues = {},
      continue_to = top,
      is_loop = true,
      break_depth = depth,
      continue_depth = depth,
    }
    self:parse_statement()
    emit_jump_to(f, Op.JUMP, top)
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
    local depth = f.scope_depth
    f.loops[#f.loops + 1] = {
      breaks = {},
      continues = {},
      is_loop = true,
      break_depth = depth,
      continue_depth = depth,
    }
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
    local target_depth = is_break and (target.break_depth or f.scope_depth)
      or (target.continue_depth or f.scope_depth)
    self:pop_scopes(target_depth)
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
  else
    self:parse_expression()
    emit(f, Op.POP)
    self:accept_punc(';')
  end
end

function Compiler:compile_iter_loop(loop, base_depth, pattern_start, pattern_mode, iter_of)
  local f = self.f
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
  local lexical = pattern_mode == 'let' or pattern_mode == 'const'
  if lexical then
    self:push_scope()
  end
  emit(f, Op.GET_VAR, keys, Op.GET_VAR, idx, Op.GET_PROP)
  local s_after = { save_lex(self.lx) }
  restore_lex(
    self.lx,
    pattern_start[1],
    pattern_start[2],
    pattern_start[3],
    pattern_start[4],
    pattern_start[5],
    pattern_start[6]
  )
  self:parse_pattern_bind(pattern_mode)
  if not (self:is_kw(iter_of and 'of' or 'in')) then
    self:fail('bad for loop header')
  end
  self:advance()
  restore_lex(self.lx, s_after[1], s_after[2], s_after[3], s_after[4], s_after[5], s_after[6])
  loop.break_depth = base_depth
  loop.continue_depth = base_depth
  self:expect_punc(')')
  f.loops[#f.loops + 1] = loop
  self:parse_statement()
  if lexical then
    self:pop_scope()
  end
  local step_pc = here(f)
  emit(f, Op.GET_VAR, idx, Op.PUSH_NUM, 1, Op.ADD, Op.SET_VAR, idx, Op.POP)
  emit_jump_to(f, Op.JUMP, top)
  table.remove(f.loops)
  local end_pc = here(f)
  patch(f, jend, end_pc)
  for _, pos in ipairs(loop.breaks) do
    patch(f, pos, end_pc)
  end
  for _, pos in ipairs(loop.continues) do
    patch(f, pos, step_pc)
  end
end

function Compiler:parse_for()
  local f = self.f
  self:expect_kw('for')
  self:expect_punc('(')
  local loop = { breaks = {}, continues = {}, is_loop = true }
  local base_depth = f.scope_depth
  local kind = nil
  local lexical_names = nil
  if self:is_kw('var') or self:is_kw('let') or self:is_kw('const') then
    kind = self.lx.value
    local p0 = { save_lex(self.lx) }
    self:advance()
    local pstart = { save_lex(self.lx) }
    local ok = pcall(function()
      self:skip_pattern()
    end)
    if ok and (self:is_kw('in') or self:is_kw('of')) then
      local iter_of = self.lx.value == 'of'
      self:advance()
      self:parse_expression()
      self:compile_iter_loop(loop, base_depth, pstart, kind, iter_of)
      return
    end
    restore_lex(self.lx, p0[1], p0[2], p0[3], p0[4], p0[5], p0[6])
    if kind == 'let' or kind == 'const' then
      loop.break_depth = base_depth
      self:push_scope()
      loop.continue_depth = f.scope_depth
      loop.lexical = true
      lexical_names = self:parse_var_decl(true)
    else
      loop.break_depth = base_depth
      loop.continue_depth = base_depth
      self:parse_var_decl(true)
    end
    self:expect_punc(';')
  elseif not self:is_punc(';') then
    local p0 = { save_lex(self.lx) }
    local ok = pcall(function()
      if self:is_punc('[') or self:is_punc('{') then
        self:skip_pattern()
      else
        self:expect_ident()
      end
    end)
    if ok and (self:is_kw('in') or self:is_kw('of')) then
      local pstart = { save_lex(self.lx) }
      local iter_of = self.lx.value == 'of'
      self:advance()
      self:parse_expression()
      local _ = pstart
      self:fail('for-in/of without declaration is not supported')
    end
    restore_lex(self.lx, p0[1], p0[2], p0[3], p0[4], p0[5], p0[6])
    loop.break_depth = base_depth
    loop.continue_depth = base_depth
    self:parse_expression()
    self:expect_punc(';')
  else
    self:expect_punc(';')
    loop.break_depth = base_depth
    loop.continue_depth = base_depth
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
  local per_iter = loop.lexical and lexical_names and #lexical_names > 0
  if per_iter then
    for _, name in ipairs(lexical_names) do
      emit(f, Op.GET_VAR, self:var_ref(name), Op.SET_PARENT_VAR, self:var_ref(name))
    end
    emit(f, Op.POP_SCOPE)
  end
  if not self:is_punc(')') then
    self:parse_expression()
    emit(f, Op.POP)
  end
  self:expect_punc(')')
  emit_jump_to(f, Op.JUMP, cond_pc)
  patch(f, jbody, here(f))
  loop.continue_to = step_pc
  if per_iter then
    self:push_scope()
    for _, name in ipairs(lexical_names) do
      emit(f, Op.GET_VAR, self:var_ref(name), Op.DECL_VAR, self:var_ref(name), Op.POP)
    end
    loop.continue_depth = f.scope_depth
    loop.break_depth = base_depth
  end
  f.loops[#f.loops + 1] = loop
  self:parse_statement()
  emit_jump_to(f, Op.JUMP, step_pc)
  table.remove(f.loops)
  if per_iter then
    f.scope_depth = f.scope_depth - 1
  end
  local end_cleanup = here(f)
  if loop.lexical then
    self:pop_scope()
  end
  local end_pc = here(f)
  if jfalse then
    patch(f, jfalse, end_cleanup)
  end
  for _, pos in ipairs(loop.breaks) do
    patch(f, pos, end_pc)
  end
  for _, pos in ipairs(loop.continues) do
    patch(f, pos, step_pc)
  end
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
    self:push_scope()
    if name then
      emit(f, Op.CATCH_STORE, str_const(f, name))
    else
      emit(f, Op.POP)
    end
    self:parse_block()
    self:pop_scope()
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
  local loop = { breaks = {}, continues = {}, is_loop = false, break_depth = f.scope_depth }
  self:push_scope()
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
  local end_cleanup = here(f)
  self:pop_scope()
  local end_pc = here(f)
  if last_fail then
    patch(f, last_fail, default_pos or end_cleanup)
  end
  if fallthrough then
    patch(f, fallthrough, end_cleanup)
  end
  for _, pos in ipairs(loop.breaks) do
    patch(f, pos, end_pc)
  end
  table.remove(f.loops)
end

function Compiler:parse_class(is_decl)
  local f = self.f
  self:expect_kw('class')
  local name = ''
  if self.lx.type == 'ident' then
    name = self.lx.value
    self:advance()
  end
  if is_decl and name == '' then
    self:fail('class declaration requires a name')
  end
  local ctx = {}
  if self:accept_kw('extends') then
    local super_name = self:new_temp_name()
    self:parse_assignment()
    emit(f, Op.SET_VAR, self:var_ref(super_name), Op.POP)
    ctx.super_name = super_name
  end
  local expr_named = not is_decl and name ~= ''
  if expr_named then
    self:push_scope()
  end
  self:expect_punc('{')
  local descs = {}
  local ctor_chunk = nil
  while not self:is_punc('}') and self.lx.type ~= 'eof' do
    local is_static = false
    if self.lx.type == 'ident' and self.lx.value == 'static' then
      local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
      self:advance()
      if self:is_punc('(') then
        restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
      else
        is_static = true
      end
    end
    local kind = 'method'
    if self.lx.type == 'ident' and (self.lx.value == 'get' or self.lx.value == 'set') then
      local p0, l0, t0, v0, fl0, ro0 = save_lex(self.lx)
      local word = self.lx.value
      self:advance()
      if
        self.lx.type == 'ident'
        or self.lx.type == 'kw'
        or self.lx.type == 'str'
        or self.lx.type == 'num'
      then
        kind = word
      else
        restore_lex(self.lx, p0, l0, t0, v0, fl0, ro0)
      end
    end
    local mname = self:prop_name()
    local mctx = { super_name = ctx.super_name, is_static = is_static }
    local chunk = self:parse_method_chunk(mname, mctx)
    if not is_static and kind == 'method' and mname == 'constructor' then
      ctor_chunk = chunk
      chunk.is_class = true
    else
      descs[#descs + 1] = { kind = kind, static = is_static, name = mname, chunk = chunk }
    end
    self:accept_punc(';')
  end
  self:expect_punc('}')
  if not ctor_chunk then
    if ctx.super_name then
      ctor_chunk = {
        code = {
          Op.GET_VAR,
          1,
          Op.GET_THIS,
          Op.GET_VAR,
          2,
          Op.CALL_SUPER,
          -1,
          Op.POP,
          Op.GET_THIS,
          Op.RETURN,
        },
        consts = { ctx.super_name, 'arguments' },
        vars = {},
        params = {},
        name = name,
        is_class = true,
      }
    else
      ctor_chunk = {
        code = { Op.PUSH_UNDEF, Op.RETURN },
        consts = {},
        vars = {},
        params = {},
        name = name,
        is_class = true,
      }
    end
  else
    ctor_chunk.is_class = true
    if name ~= '' then
      ctor_chunk.name = name
    end
  end
  local ctor_idx = add_const(f, ctor_chunk)
  emit(f, Op.MAKE_FUNCTION, ctor_idx)
  if is_decl or expr_named then
    emit(f, Op.DUP, Op.DECL_VAR, self:var_ref(name), Op.POP)
  end
  local cls_name = self:new_temp_name()
  emit(f, Op.SET_VAR, self:var_ref(cls_name), Op.POP)
  if ctx.super_name then
    emit(
      f,
      Op.GET_VAR,
      self:var_ref(cls_name),
      Op.GET_VAR,
      self:var_ref(ctx.super_name),
      Op.SET_PROTO,
      Op.POP
    )
    emit(
      f,
      Op.GET_VAR,
      self:var_ref(cls_name),
      Op.PUSH_STR,
      str_const(f, 'prototype'),
      Op.GET_PROP,
      Op.GET_VAR,
      self:var_ref(ctx.super_name),
      Op.PUSH_STR,
      str_const(f, 'prototype'),
      Op.GET_PROP,
      Op.SET_PROTO,
      Op.POP
    )
  end
  for _, d in ipairs(descs) do
    local idx = add_const(f, d.chunk)
    emit(f, Op.GET_VAR, self:var_ref(cls_name))
    if not d.static then
      emit(f, Op.PUSH_STR, str_const(f, 'prototype'), Op.GET_PROP)
    end
    emit(f, Op.PUSH_STR, str_const(f, d.name), Op.MAKE_FUNCTION, idx)
    if d.kind == 'method' then
      emit(f, Op.INIT_PROP)
    elseif d.kind == 'get' then
      emit(f, Op.INIT_GETTER)
    else
      emit(f, Op.INIT_SETTER)
    end
    emit(f, Op.POP)
  end
  if is_decl then
    return name
  end
  emit(f, Op.GET_VAR, self:var_ref(cls_name))
  if expr_named then
    self:pop_scope()
  end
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
    is_module = f.is_module == true,
    is_arrow = f.is_arrow == true,
    is_class = f.is_class == true,
    is_async = f.is_async == true,
    imports = f.imports,
    length = f.length,
    rest_name = f.rest_name,
    rest_index = f.rest_index,
  }
end

function Compiler.compile_lexer(lexer, opts)
  opts = opts or {}
  local self = Compiler.new_lexer(lexer)
  local root = new_func(nil, opts.module and '<module>' or '<script>', {}, not opts.module)
  root.is_module = opts.module == true
  root.loops = {}
  self.f = root
  self:advance()
  while self.lx.type ~= 'eof' do
    self:parse_statement()
  end
  return self:finish_function(root)
end

function Compiler.compile(source, opts)
  return Compiler.compile_lexer(Lexer.new(source), opts)
end

return Compiler
