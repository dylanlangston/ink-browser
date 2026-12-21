import re, sys
src=open('/tmp/opencode/perf-lab/vm_fast.lua').read()
src=src.replace("""local function execute(state, limit)
  local rt, stack = state.rt, state.stack
  local fr, code, consts""","""local function execute(state, limit)
  local rt, stack = state.rt, state.stack
  local UNDEF, NULL = V.UNDEF, V.NULL
  local fr, code, consts""",1)
opnames=[]
for line in open('/tmp/opencode/wt-perf/src/js/opcodes.lua'):
    m=re.match(r"\s*'([A-Z0-9_]+)',", line)
    if m: opnames.append(m.group(1))
start=src.index('  if op == Op.PUSH_UNDEF then')
endmark="  else\n    error('unknown opcode ' .. tostring(op))\n  end\n  ran = ran + 1"
end=src.index(endmark)
chain=src[start:end]
lines=chain.split('\n'); branches={}; cur=None; cur_lines=[]
def flush():
    global cur,cur_lines
    if cur:
        body='\n'.join(cur_lines)
        for nm in cur: branches[opnames.index(nm)+1 if nm in opnames else -1]=body
    cur=None; cur_lines=[]
for ln in lines:
    m=re.match(r'^  (?:if|elseif) op == Op\.([A-Z0-9_]+)(?: or op == Op\.([A-Z0-9_]+))? then$', ln)
    if m: flush(); cur=[x for x in (m.group(1),m.group(2)) if x]
    else:
        if cur is not None: cur_lines.append(ln)
flush()
for i,nm in enumerate(opnames,1):
    if i not in branches: branches[i]="    error('unknown opcode ' .. tostring(op))"
overrides={
'PUSH_UNDEF': "    stack[#stack+1] = UNDEF",
'PUSH_NULL': "    stack[#stack+1] = NULL",
'PUSH_TRUE': "    stack[#stack+1] = true",
'PUSH_FALSE': "    stack[#stack+1] = false",
'PUSH_NUM': "    local v = code[fr.pc]; fr.pc = fr.pc + 1; stack[#stack+1] = v",
'PUSH_STR': "    local idx = code[fr.pc]; fr.pc = fr.pc + 1; stack[#stack+1] = consts[idx]",
'POP': "    stack[#stack] = nil",
'GET_VAR': """    local name = consts[code[fr.pc]]; fr.pc = fr.pc + 1
    local env = fr.env
    local v = rawget(env.vars, name)
    if v == nil then v = lookup_var(rt, env, name) end
    stack[#stack+1] = v""",
'SET_VAR': """    local n = #stack; local val = stack[n]; stack[n] = nil
    local name = consts[code[fr.pc]]; fr.pc = fr.pc + 1
    local env = fr.env
    if rawget(env.vars, name) ~= nil and not (env.immutable and env.immutable[name]) then env.vars[name] = val else set_var(rt, env, name, val) end
    stack[#stack+1] = val""",
'JFALSE': """    local target = code[fr.pc]; fr.pc = fr.pc + 1
    local n = #stack; local v = stack[n]; stack[n] = nil
    local tr
    if v == nil or v == UNDEF or v == NULL or v == false then tr = false
    elseif type(v) == 'number' then tr = (v ~= 0 and v == v)
    elseif type(v) == 'string' then tr = (#v > 0)
    else tr = true end
    if not tr then fr.pc = target end""",
'JTRUE': """    local target = code[fr.pc]; fr.pc = fr.pc + 1
    local n = #stack; local v = stack[n]; stack[n] = nil
    local tr
    if v == nil or v == UNDEF or v == NULL or v == false then tr = false
    elseif type(v) == 'number' then tr = (v ~= 0 and v == v)
    elseif type(v) == 'string' then tr = (#v > 0)
    else tr = true end
    if tr then fr.pc = target end""",
'JUMP': "    fr.pc = code[fr.pc]",
'ADD': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    if type(a) == 'number' and type(b) == 'number' then stack[#stack+1] = a + b
    else stack[#stack+1] = V.add(rt, a, b) end""",
'SUB': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local na = type(a) == 'number' and a or V.to_number(rt, a)
    local nb = type(b) == 'number' and b or V.to_number(rt, b)
    stack[#stack+1] = na - nb""",
'MUL': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local na = type(a) == 'number' and a or V.to_number(rt, a)
    local nb = type(b) == 'number' and b or V.to_number(rt, b)
    stack[#stack+1] = na * nb""",
'DIV': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local na = type(a) == 'number' and a or V.to_number(rt, a)
    local nb = type(b) == 'number' and b or V.to_number(rt, b)
    stack[#stack+1] = na / nb""",
'MOD': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local na = type(a) == 'number' and a or V.to_number(rt, a)
    local nb = type(b) == 'number' and b or V.to_number(rt, b)
    stack[#stack+1] = na % nb""",
'POW': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local na = type(a) == 'number' and a or V.to_number(rt, a)
    local nb = type(b) == 'number' and b or V.to_number(rt, b)
    stack[#stack+1] = na ^ nb""",
'LT': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    if type(a) == 'number' and type(b) == 'number' then stack[#stack+1] = a < b
    else stack[#stack+1] = V.relational(rt, a, b, 'lt') end""",
'LE': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    if type(a) == 'number' and type(b) == 'number' then stack[#stack+1] = a <= b
    else stack[#stack+1] = V.relational(rt, a, b, 'le') end""",
'GT': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    if type(a) == 'number' and type(b) == 'number' then stack[#stack+1] = a > b
    else stack[#stack+1] = V.relational(rt, a, b, 'gt') end""",
'GE': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    if type(a) == 'number' and type(b) == 'number' then stack[#stack+1] = a >= b
    else stack[#stack+1] = V.relational(rt, a, b, 'ge') end""",
'SEQ': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local eq = (a == b) and not (type(a) == 'number' and a ~= a)
    stack[#stack+1] = eq""",
'SNEQ': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local eq = (a == b) and not (type(a) == 'number' and a ~= a)
    stack[#stack+1] = not eq""",
'EQ': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local ta, tb = type(a), type(b)
    if (a == b) or (ta == tb and (ta == 'number' or ta == 'string' or ta == 'boolean')) then
      stack[#stack+1] = (a == b) and not (ta == 'number' and a ~= a)
    else stack[#stack+1] = V.equals(rt, a, b) end""",
'NEQ': """    local n = #stack; local b = stack[n]; local a = stack[n-1]; stack[n] = nil; stack[n-1] = nil
    local ta, tb = type(a), type(b)
    if (a == b) or (ta == tb and (ta == 'number' or ta == 'string' or ta == 'boolean')) then
      stack[#stack+1] = not ((a == b) and not (ta == 'number' and a ~= a))
    else stack[#stack+1] = not V.equals(rt, a, b) end""",
'NEG': """    local v = stack[#stack]; stack[#stack] = nil
    if type(v) == 'number' then stack[#stack+1] = -v else stack[#stack+1] = -V.to_number(rt, v) end""",
'POS': """    local v = stack[#stack]; stack[#stack] = nil
    if type(v) == 'number' then stack[#stack+1] = v else stack[#stack+1] = V.to_number(rt, v) end""",
'NOT': """    local v = stack[#stack]; stack[#stack] = nil
    local tr
    if v == nil or v == UNDEF or v == NULL or v == false then tr = false
    elseif type(v) == 'number' then tr = (v ~= 0 and v == v)
    elseif type(v) == 'string' then tr = (#v > 0)
    else tr = true end
    stack[#stack+1] = not tr""",
'GET_PROP': """    local key = pop(stack); local obj = pop(stack)
    if type(obj) == 'table' and obj.__js_obj and obj.host == nil and obj.getters == nil and not obj.__js_symbol then
      local p = obj.props
      if p ~= nil then
        local v = rawget(p, key)
        if v ~= nil then stack[#stack+1] = v; goto get_prop_done end
      end
      if obj.class == 'Array' and key == 'length' then stack[#stack+1] = obj.array_len or 0; goto get_prop_done end
    end
    stack[#stack+1] = V.get(rt, obj, key)
    ::get_prop_done::""",
'GET_ELEM': """    local key = pop(stack); local obj = pop(stack)
    if type(obj) == 'table' and obj.__js_obj and obj.host == nil and obj.getters == nil and not obj.__js_symbol then
      local k = key
      if type(k) == 'number' then k = tostring(k) end
      local p = obj.props
      if p ~= nil then
        local v = rawget(p, k)
        if v ~= nil then stack[#stack+1] = v; goto get_elem_done end
      end
      if obj.class == 'Array' and k == 'length' then stack[#stack+1] = obj.array_len or 0; goto get_elem_done end
    end
    stack[#stack+1] = V.get(rt, obj, key)
    ::get_elem_done::""",
'SET_PROP': """    local val = pop(stack); local key = pop(stack); local obj = pop(stack)
    if type(obj) == 'table' and obj.__js_obj and obj.host == nil and obj.setters == nil and obj.getters == nil and obj.extensible ~= false and obj.class ~= 'Array' then
      local p = obj.props
      if p ~= nil then
        local old = rawget(p, key)
        if old ~= nil then p[key] = val; stack[#stack+1] = val; goto set_prop_done end
        if obj.proto == nil or obj.proto == rt.Object_proto then
          obj.order[#obj.order+1] = key; p[key] = val; stack[#stack+1] = val; goto set_prop_done
        end
      end
    end
    V.set(rt, obj, key, val); stack[#stack+1] = val
    ::set_prop_done::""",
'SET_ELEM': """    local val = pop(stack); local key = pop(stack); local obj = pop(stack)
    if type(obj) == 'table' and obj.__js_obj and obj.host == nil and obj.setters == nil and obj.getters == nil and obj.extensible ~= false and obj.class ~= 'Array' then
      local k = type(key) == 'number' and tostring(key) or key
      local p = obj.props
      if p ~= nil then
        local old = rawget(p, k)
        if old ~= nil then p[k] = val; stack[#stack+1] = val; goto set_elem_done end
        if obj.proto == nil or obj.proto == rt.Object_proto then
          obj.order[#obj.order+1] = k; p[k] = val; stack[#stack+1] = val; goto set_elem_done
        end
      end
    end
    V.set(rt, obj, key, val); stack[#stack+1] = val
    ::set_elem_done::""",
'GET_PROP_KEEP': """    local key = stack[#stack]; local obj = stack[#stack-1]
    if type(obj) == 'table' and obj.__js_obj and obj.host == nil and obj.getters == nil and not obj.__js_symbol then
      local p = obj.props
      if p ~= nil then
        local v = rawget(p, key)
        if v ~= nil then stack[#stack+1] = v; goto get_prop_keep_done end
      end
      if obj.class == 'Array' and key == 'length' then stack[#stack+1] = obj.array_len or 0; goto get_prop_keep_done end
    end
    stack[#stack+1] = V.get(rt, obj, key)
    ::get_prop_keep_done::""",
'GET_METHOD': """    local key = pop(stack); local obj = pop(stack)
    local fn
    if type(obj) == 'table' and obj.__js_obj and obj.host == nil and obj.getters == nil and not obj.__js_symbol then
      local p = obj.props
      if p ~= nil then fn = rawget(p, key) end
    end
    if fn == nil then fn = V.get(rt, obj, key) end
    stack[#stack+1] = fn; stack[#stack+1] = obj""",
}
for i,nm in enumerate(opnames,1):
    if nm in overrides: branches[i]=overrides[nm]
def build(lo,hi,indent):
    if lo>hi: return []
    b0=branches[lo]
    if lo==hi or all(branches[i]==b0 for i in range(lo,hi+1)):
        return [('  '*indent)+l for l in b0.strip('\n').split('\n')]
    mid=(lo+hi)//2
    out=[('  '*indent)+f'if op <= {mid} then']
    out+=build(lo,mid,indent+1)
    out.append(('  '*indent)+'else')
    out+=build(mid+1,hi,indent+1)
    out.append(('  '*indent)+'end')
    return out
tree=build(1,len(opnames),1)
new_code="  if op >= 1 and op <= %d then\n%s\n  else\n    error('unknown opcode ' .. tostring(op))\n  end" % (len(opnames), '\n'.join('  '+x for x in tree))
new_src=src[:start]+new_code+src[end+len("  else\n    error('unknown opcode ' .. tostring(op))\n  end"):]
out=sys.argv[1] if len(sys.argv)>1 else '/tmp/opencode/perf-lab/vm_fast4.lua'
open(out,'w').write(new_src)
print('wrote',out,len(new_src))
