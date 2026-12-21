local VM = dofile('src/js/vm.lua')
local DOM = dofile('src/js/dom.lua')
local V = VM.V

local function run(src, opts)
  local rt = VM.new(opts)
  local ok, res, err = pcall(VM.run, rt, src, opts)
  if not ok then
    return nil, type(res) == 'table' and V.to_string(rt, res.value or res) or tostring(res)
  end
  if res == nil and err then
    return nil, tostring(err)
  end
  return rawget(rt.global.props, 'result'), rt
end

local function js(src, expected, label)
  local v, err = run(src)
  if v == nil and err then
    fail(label .. ': error ' .. tostring(err))
    return
  end
  local rt = select(2, run('result = 0;'))
  local text = V.to_string(rt, v)
  if text ~= expected then
    fail(label .. ': expected ' .. tostring(expected) .. ', got ' .. text)
  else
    check(true, label)
  end
end

js('result = 1 + 2 * 3;', '7', 'precedence')
js('var x = 10; x += 5; result = x;', '15', 'compound assignment')
js('result = (1 && 2) + "," + (0 || 7) + "," + (0 && 7);', '2,7,0', 'short circuit')
js('var a = 5; result = (a > 0 ? "yes" : "no");', 'yes', 'ternary')
js('var s = ""; for (var i = 0; i < 5; i++) s += i; result = s;', '01234', 'for loop')
js(
  'var n = 0; for (var i = 0; i < 5; i++) { if (i == 2) continue; if (i == 4) break; n += i; } result = n;',
  '4',
  'break continue'
)
js(
  'function f() { function hoisted() { return 1; } var n = 0; for (var i = 0; i < 3; i++) n += i; return n + hoisted(); } result = f();',
  '4',
  'for loop survives hoisted function prologue shift'
)
js(
  'function f() { function hoisted() { return 1; } var i = 0; while (i < 3) i++; return i + hoisted(); } result = f();',
  '4',
  'while loop survives hoisted function prologue shift'
)
js(
  'function f() { function hoisted() { return 1; } var n = 0; for (var x of [1, 2]) n += x; return n + hoisted(); } result = f();',
  '4',
  'for-of loop survives hoisted function prologue shift'
)
js('var i=0,s=0; while (i<3) { i++; s+=i; } result=s;', '6', 'while loop')
js('var i=0; do { i++; } while (i<4); result=i;', '4', 'do while')
js('var k=""; for (var p in {a:1,b:2}) k += p; result=k;', 'ab', 'for in')
js('var out=[]; for (var v of [4,5,6]) out.push(v); result=out.join("-");', '4-5-6', 'for of')
js(
  'var r=""; switch (2) { case 1: r="one"; break; case 2: r="two"; break; default: r="x"; } result=r;',
  'two',
  'switch'
)
js(
  'var r=""; switch (1) { case 1: r+="a"; case 2: r+="b"; break; default: r+="c"; } result=r;',
  'ab',
  'switch fallthrough'
)
js('function add(a,b){return a+b;} result=add(3,4);', '7', 'function declaration hoisting')
js('result = f(4); function f(x){ return x*2; }', '8', 'call before declaration')
js(
  'var f = function fact(n){ return n<=1 ? 1 : n*fact(n-1); }; result=f(5);',
  '120',
  'named function expression'
)
js(
  'function outer(){ var x=1; return function(){ x++; return x; }; } var g=outer(); g(); result=g();',
  '3',
  'closure'
)
js('function f(){ return arguments.length + arguments[0]; } result=f(4,5);', '6', 'arguments')
js('function add(a,b){return a+b;} result=add.call(null,2,3)+","+add.apply(null,[4,5]);', '5,9', 'call apply')
js('function add(a,b){return a+b;} var f=add.bind(null,10); result=f(5);', '15', 'bind')
js('var a=[1,2,3]; a.push(4); result=a.map(function(x){return x*2;}).join("-");', '2-4-6-8', 'array map push')
js(
  'result=[1,2,3,4].filter(function(x){return x%2==0;}).reduce(function(a,b){return a+b;},0);',
  '6',
  'filter reduce'
)
js(
  'result=[3,1,2].sort().join(",")+"|"+[10,2].sort(function(a,b){return a-b;}).join(",");',
  '1,2,3|2,10',
  'sort'
)
js('var a=[1,2,3]; a.splice(1,1,9); result=a.join(",");', '1,9,3', 'splice')
js('var a=[1,2,3]; result=a.slice(1).concat([4]).reverse().join("");', '432', 'slice concat reverse')
js('result="hello world".replace(/o/g,"0");', 'hell0 w0rld', 'regex replace')
js('result=/a+/i.test("BAA")+","+new RegExp("x+").test("ax");', 'true,true', 'regex test')
js('result="a,b,c".split(",").reverse().join("|");', 'c|b|a', 'string split')
js(
  'result="abcdef".slice(1)+"|"+"abcdef".substring(4,2)+"|"+"abcdef".substr(2,3);',
  'bcdef|cd|cde',
  'string slices'
)
js('result=" x ".trim()+"|"+"abc".toUpperCase()+"|"+"ab".repeat(3);', 'x|ABC|ababab', 'string methods')
js('result=String(null)+String(undefined)+typeof null;', 'nullundefinedobject', 'null undefined typeof')
js('result=(5).toFixed(2)+","+(255).toString(16);', '5.00,ff', 'number formatting')
js('result=parseInt("0x10")+","+parseFloat("2.5")+","+isNaN(parseInt("x"));', '16,2.5,true', 'parse numbers')
js('result=encodeURIComponent("a b&c");', 'a%20b%26c', 'uri encode')
js('result=Math.max(1,5,3)+","+Math.floor(2.8)+","+Math.round(2.5);', '5,2,3', 'math')
js('result=JSON.stringify({a:1,b:[true,"x"],c:null});', '{"a":1,"b":[true,"x"],"c":null}', 'json stringify')
js('result=JSON.parse("{\\"a\\":42}").a;', '42', 'json parse')
js('var o={a:1}; delete o.a; result="a" in o;', 'false', 'delete and in')
js('var o={a:1}; result=Object.keys(o).join(",");', 'a', 'object keys')
js('var p={x:1}; var c=Object.create(p); c.y=2; result=c.x+c.y;', '3', 'prototype chain')
js(
  'function Point(x,y){this.x=x;this.y=y;} Point.prototype.sum=function(){return this.x+this.y;}; var p=new Point(2,3); result=p.sum()+","+(p instanceof Point);',
  '5,true',
  'constructor prototype'
)
js('var o={n:5}; o.n++; ++o.n; result=o.n;', '7', 'member increment')
js('var o={}; o["x"]=3; result=o.x;', '3', 'computed property')
js('var out=""; try { throw "boom"; } catch (e) { out="caught "+e; } result=out;', 'caught boom', 'try catch')
js(
  'var out=""; try { null.x; } catch(e) { out=e instanceof TypeError; } result=out;',
  'true',
  'TypeError caught'
)
js('result = typeof missingName;', 'undefined', 'typeof undeclared')
js('result = eval("2+3") * 2;', '10', 'global eval')
js('var d=new Date(1000); result=(d instanceof Date)+","+d.getTime();', 'true,1000', 'date')
js(
  'result=(null==undefined)+","+(null===undefined)+","+(0=="")+","+(0==="");',
  'true,false,true,false',
  'equality'
)
js('result=1+"2"+(3+4);', '127', 'string concatenation')
js('result="" + 5/2 + "," + (1/0);', '2.5,Infinity', 'number division')
js('let x=1; { let x=2; result=x; } result=result+","+x;', '2,1', 'let block scoping')
js(
  'const x=3; var e=""; try { x=9; } catch (err) { e=err instanceof TypeError; } result=x+","+e;',
  '3,true',
  'const binding'
)
js(
  'function f(){ const x=3; x=9; return x; } var e=""; try { f(); } catch (err) { e=err instanceof TypeError; } result=e;',
  'true',
  'const binding in function scope'
)
js('const f=(a,b=2)=>a+b; result=f(3);', '5', 'arrow default parameter')
js('var o={n:5,f:function(){return (x=>x+this.n)(2);}}; result=o.f();', '7', 'arrow lexical this')
js('function f(){return (()=>arguments[0])();} result=f(8);', '8', 'arrow lexical arguments')
js('var a=1,b=2; var t=`${a}+${b}=${a+b}`; result=t;', '1+2=3', 'template literal')
js('var t=`a${`b${2}`}c`; result=t;', 'ab2c', 'nested template literal')
js(
  'function f(a=2,b=a+1,...r){return a+","+b+","+r.join(":");} result=f(undefined,undefined,7,8);',
  '2,3,7:8',
  'default and rest parameters'
)
js('function f({a,b=4},[c=5]){return a+b+c;} result=f({a:1},[]);', '10', 'destructuring parameters')
js('const f=({x})=>x*2; result=f({x:6});', '12', 'arrow destructuring parameter')
js('var a=[1,2]; var b=[0,...a,3]; result=b.join(",");', '0,1,2,3', 'array spread')
js('function s(a,b,c){return a+b+c;} var a=[1,2]; result=s(...a,3);', '6', 'call spread')
js('var o={x:5,m:function(...a){return this.x+a.length;}}; result=o.m(...[1,2]);', '7', 'method spread this')
js('function C(a,b){this.v=a+b;} var p=[3,4]; result=new C(...p).v;', '7', 'new spread')
js('var a=1,b=2; result=JSON.stringify({a,b});', '{"a":1,"b":2}', 'object shorthand')
js('var o={x:1,f(y){return this.x+y;}}; result=o.f(2);', '3', 'object method shorthand')
js('var o={get x(){return 4;},set x(v){this._x=v;}}; o.x=9; result=o.x+","+o._x;', '4,9', 'object accessors')
js('var [a,b=5]=[1]; var {x,y:z=9}={x:4}; result=a+","+b+","+x+","+z;', '1,5,4,9', 'destructuring defaults')
js('var o={a:{b:3}}; var {a:{b}}=o; result=b;', '3', 'nested destructuring')
js('var a=[1,2,3]; var [h,...t]=a; result=h+":"+t.join(",");', '1:2,3', 'array rest destructuring')
js('var a=1,b=2; [a,b]=[b,a]; result=a+","+b;', '2,1', 'destructuring assignment')
js('var a,b; ({a,b}={a:5,b:6}); result=a+b;', '11', 'object destructuring assignment')
js('var out=[]; for (const v of "abc") out.push(v); result=out.join("-");', 'a-b-c', 'for of string')
js(
  'var out=[]; for (const [k,v] of new Map([["x",1],["y",2]])) out.push(k+v); result=out.join(",");',
  'x1,y2',
  'for of map destructuring'
)
js(
  'var fs=[]; for (let i=0;i<3;i++) fs.push(()=>i); result=fs.map(f=>f()).join(",");',
  '0,1,2',
  'for let per iteration'
)
js('var o={x:{y:4}}; result=o?.x?.y ?? 0;', '4', 'optional chaining')
js('var o=null; result=o?.a.b ?? "none";', 'none', 'optional chaining short circuit')
js('var o={x:5,f:function(a){return this.x+a;}}; result=o?.f(2) ?? 0;', '7', 'optional method call')
js('var f=null; result=f?.(1) ?? "no";', 'no', 'optional call')
js(
  'var n=0; var a=null; var v=a ?? (n=5); var b=1; var w=b ?? (n=9); result=v+","+w+","+n;',
  '5,1,5',
  'nullish coalescing short circuit'
)
js(
  'class A{constructor(x){this.x=x;} get v(){return this.x;} set v(n){this.x=n;} m(){return this.x+1;} static s(){return 42;}} var a=new A(5); a.v=7; result=a.v+","+a.m()+","+A.s();',
  '7,8,42',
  'class methods accessors static'
)
js(
  'class A{constructor(x){this.x=x;} m(){return "A"+this.x;}} class B extends A{constructor(x){super(x);} m(){return super.m()+"B";}} result=new B(2).m();',
  'A2B',
  'class inheritance super'
)
js(
  'class A{constructor(x){this.x=x;} get v(){return this.x;}} class B extends A{get v(){return super.v+1;}} result=new B(4).v;',
  '5',
  'super getter receiver'
)
js('class A{static m(){return 3;}} class B extends A{} result=B.m();', '3', 'static method inheritance')
js(
  'class A{constructor(x){this.x=x;}} class B extends A{} result=new B(9).x;',
  '9',
  'default derived constructor'
)
js('var C=class D{m(){return D;}}; result=new C().m()===C;', 'true', 'named class expression')
js(
  'try{ new (()=>1)(); result="no"; }catch(e){ result=e instanceof TypeError; }',
  'true',
  'arrow not constructor'
)
js(
  'try{ class C{}; C(); result="no"; }catch(e){ result=e instanceof TypeError; }',
  'true',
  'class requires new'
)
js(
  'var m=new Map([["a",1],["b",2]]); var out=[]; for (var [k,v] of m) out.push(k+v); result=m.size+","+m.get("a")+","+m.has("b")+","+m.delete("a")+","+out.join(",");',
  '2,1,true,true,a1,b2',
  'map basics'
)
js(
  'var m=new Map([["a",1],["b",2]]); result=[...m.keys()].join(",")+"|"+m.values().next().value+"|"+m.entries().next().value.join(":");',
  'a,b|1|a:1',
  'map iterators'
)
js(
  'var s=new Set([1,2,2,3]); s.add(4); s.delete(2); result=s.size+","+[...s].join("-")+","+s.has(3);',
  '3,1-3-4,true',
  'set basics'
)
js(
  'var w=new WeakMap(); var k={}; w.set(k,7); var a=w.get(k)+","+w.has(k); w.delete(k); result=a+","+w.has(k);',
  '7,true,false',
  'weakmap basics'
)
js(
  'var a=Symbol("x"); var b=Symbol("x"); result=(typeof a)+","+(a===b)+","+(Symbol.for("q")===Symbol.for("q"))+","+String(a)+","+Symbol.keyFor(Symbol.for("q"));',
  'symbol,false,true,Symbol(x),q',
  'symbol basics'
)
js(
  'var s=Symbol("k"); var o={}; o[s]=42; result=o[s]+","+Object.keys(o).length;',
  '42,1',
  'symbol property key'
)
js(
  'var log=[]; Promise.resolve().then(function(){log.push("micro"); result=log.join(",");}); log.push("sync");',
  'sync,micro',
  'promise microtask ordering'
)
js(
  'var log=[]; Promise.resolve(1).then(function(v){log.push(v); return v+1;}).then(function(v){log.push(v); result=log.join(",");});',
  '1,2',
  'promise chaining'
)
js(
  'Promise.all([Promise.resolve(1),2,Promise.resolve(3)]).then(function(a){result=a.join(",");});',
  '1,2,3',
  'promise all'
)
js(
  'new Promise(function(res,rej){rej("bad");}).catch(function(e){result="caught:"+e;});',
  'caught:bad',
  'promise reject catch'
)
js(
  'new Promise(function(res){throw new Error("boom");}).catch(function(e){result=e.message;});',
  'boom',
  'promise executor throw'
)
js(
  'Promise.resolve(1).then(function(){throw "x";}).catch(function(e){return "ok:"+e;}).then(function(v){result=v;});',
  'ok:x',
  'promise handler throw'
)
js(
  'var u=new URL("https://user:pass@Example.com:8080/a/b?x=1&y=a+b#frag"); result=[u.protocol,u.username,u.password,u.hostname,u.port,u.host,u.pathname,u.search,u.hash,u.origin].join("|");',
  'https:|user|pass|example.com|8080|example.com:8080|/a/b|?x=1&y=a+b|#frag|https://example.com:8080',
  'url parsing'
)
js(
  'var u=new URL("/path?q=2","https://example.com/a/b"); result=u.href;',
  'https://example.com/path?q=2',
  'url relative resolve'
)
js(
  'var u=new URL("https://example.com/?a=1"); var sp=u.searchParams; sp.set("a","9"); sp.append("c","hi there"); result=sp.get("a")+","+u.search+","+sp.toString();',
  '9,?a=9&c=hi+there,a=9&c=hi+there',
  'url search params sync'
)
js(
  'var sp=new URLSearchParams("x=1&x=2&y=hello+world"); var out=[]; sp.forEach(function(v,k){out.push(k+v);}); result=sp.getAll("x").join(",")+"|"+sp.get("y")+"|"+out.join(",");',
  '1,2|hello world|x1,x2,yhello world',
  'urlsearchparams api'
)
js(
  'result=/foo(?=bar)/.test("foobar")+","+/foo(?!bar)/.test("foobar")+","+/foo(?!bar)/.test("foobaz");',
  'true,false,true',
  'regex lookahead'
)
js(
  'var m=/([a-z]+)([0-9]+)/.exec("abc123def"); result=m[0]+","+m[1]+","+m[2]+","+m.index;',
  'abc123,abc,123,0',
  'regex captures exec'
)
js(
  'var m=/(?:^|,)(\\w+)/g; var out=[]; var x; while((x=m.exec("a,b,c"))) out.push(x[1]); result=out.join("");',
  'abc',
  'regex global exec lastIndex'
)
js('result=/(?<word>[a-z]+)-\\k<word>/.exec("hi-hi").groups.word;', 'hi', 'regex named group')
js('result=/(\\3)(\\1)(a)/.exec("cat").join("|");', 'a|||a', 'regex future backreference')
js(
  'result=/a{2,3}/.exec("aaaa")[0]+","+/a+?/.exec("aaa")[0]+","+/(?:a|ab)+/.exec("xabab")[0];',
  'aaa,a,a',
  'regex quantifiers alternation'
)
js(
  'result=/\\bword\\b/.test("a word!")+","+/^x$/m.test("a\\nx\\nb")+","+/a.b/s.test("a\\nb");',
  'true,true,true',
  'regex flags and boundaries'
)
js('result="a1b2c3".replace(/([a-z])([0-9])/g,"$2$1");', '1a2b3c', 'regex replace captures')
js(
  'result="one two".replace(/(\\w+)/g,function(w,cap,off){return w.toUpperCase()+off;});',
  'ONE0 TWO4',
  'regex replace callback'
)
js(
  'result="a1b2".split(/\\d/).join(",")+"|"+"a1b2c".match(/\\d/g).join("");',
  'a,b,|12',
  'regex split and match'
)
js(
  'try{ new RegExp("("); result="no"; }catch(e){ result=e instanceof SyntaxError; }',
  'true',
  'regex syntax error'
)
js('result=/[]/.test("")+","+/[^]/.test("a");', 'false,true', 'regex empty classes')

local rt = VM.new()
local v, err = VM.run(rt, 'result = 1 +;')
check(v == nil and err ~= nil, 'syntax errors are reported')

local timer_fns = {}
local timer_rt = VM.new({
  hooks = {
    set_timer = function(fn)
      timer_fns[#timer_fns + 1] = fn
      return #timer_fns
    end,
    clear_timer = function() end,
  },
})
local timer_res = VM.run(
  timer_rt,
  'new Promise(function(res){ setTimeout(function(){ res(5); }, 10); }).then(function(v){ result=v; });'
)
check(timer_res ~= nil, 'promise timer setup')
eq(rawget(timer_rt.global.props, 'result'), nil, 'promise waits for timer')
timer_rt.call(timer_fns[1], timer_rt.global, {})
VM.drain_microtasks(timer_rt)
eq(V.to_string(timer_rt, rawget(timer_rt.global.props, 'result')), '5', 'promise resolves from timer')

local steps_rt = VM.new()
local chunk = assert(VM.compile('var x = 0; x = 5; x + 3;'))
local st = VM.start(steps_rt, chunk)
local guard = 0
local status
repeat
  status = VM.step(st, 1)
  guard = guard + 1
until status ~= 'running' or guard > 1000
check(guard > 3, 'single stepping executes one instruction at a time')
eq(status, 'done', 'single stepping reaches done')
eq(st.steps, guard, 'one instruction per step')

local dom_html =
  '<html><head><title>Before</title></head><body><main><p id="a">one</p><div id="out"></div></main><script>x</script></body></html>'
local dom_ctx = {
  files = {
    size = function()
      return #dom_html
    end,
    read = function(_, _, off, len)
      return dom_html:sub(off + 1, off + len)
    end,
    remove = function() end,
  },
}
local doc = DOM.build(dom_ctx, 'page.html', 'https://example.org/', {})
local dom_rt = VM.new()
DOM.install(dom_rt, doc)
local function dom_run(src)
  local ok, res = pcall(VM.run, dom_rt, src)
  if not ok then
    return nil, type(res) == 'table' and V.to_string(dom_rt, res.value or res) or tostring(res)
  end
  return res
end
dom_run([[
document.title = 'After';
document.getElementById('a').textContent = 'two';
var p = document.createElement('p');
p.textContent = 'three';
document.getElementById('out').appendChild(p);
document.getElementById('a').setAttribute('data-x', '1');
result = document.getElementById('out').children.length;
]])
eq(V.to_string(dom_rt, rawget(dom_rt.global.props, 'result')), '1', 'dom mutation count')
local serialized = DOM.serialize(doc)
check(serialized:find('After', 1, true) ~= nil, 'title mutation serialized')
check(serialized:find('>two<', 1, true) ~= nil, 'textContent serialized')
check(serialized:find('three', 1, true) ~= nil, 'created element serialized')
check(serialized:find('data-x="1"', 1, true) ~= nil, 'attribute mutation serialized')
check(not serialized:find('<script', 1, true), 'scripts stripped from rendered DOM')
local streamed_chunks = {}
local streamed_total = DOM.serialize(doc, function(part)
  streamed_chunks[#streamed_chunks + 1] = part
  return true
end)
eq(streamed_total, #serialized, 'streaming serialize reports byte count')
eq(table.concat(streamed_chunks), serialized, 'streaming serialize matches string form')
eq(
  select(
    1,
    DOM.serialize(doc, function()
      return false
    end)
  ),
  nil,
  'sink failure aborts streaming serialize'
)
dom_run([[
var s = document.createElement('div');
s.id = ' ';
s.appendChild(document.createTextNode('kept'));
document.body.appendChild(s);
]])
check(DOM.serialize(doc):find('id=" "', 1, true) ~= nil, 'whitespace id elements stay serialized')
dom_run([[
var body = document.body;
var b = document.createElement('button');
var n = 0;
b.addEventListener('click', function () { n++; });
b.click();
result = n;
]])
eq(V.to_string(dom_rt, rawget(dom_rt.global.props, 'result')), '1', 'event listener dispatch')
dom_run([[
document.write('<p id="w">written</p>');
result = document.getElementById('w').textContent;
]])
eq(V.to_string(dom_rt, rawget(dom_rt.global.props, 'result')), 'written', 'document.write parses markup')

js(
  'result=""; async function f(x){ var y = await Promise.resolve(x + 1); return y * 2; } f(4).then(function(v){ result="async:" + v; });',
  'async:10',
  'async function resolves awaited promise'
)
js(
  'result=""; var f = async (x) => (await Promise.resolve(x)) + 3; f(4).then(function(v){ result="arrow:" + v; });',
  'arrow:7',
  'async arrow awaits'
)
js(
  'result=""; var resolveLater; async function g(){ var v = await new Promise(function(r){ resolveLater = r; }); return "got:" + v; } var p = g(); resolveLater("yes"); p.then(function(s){ result = s; });',
  'got:yes',
  'async function resumes pending promise'
)
js(
  'result=""; async function h(){ try { await Promise.reject("bad"); } catch (e) { return "caught:" + e; } } h().then(function(v){ result=v; });',
  'caught:bad',
  'async await rejected promise catches'
)
js(
  'async function k(){ return 5; } result = typeof k() + ":" + (k() instanceof Promise);',
  'object:true',
  'async function returns Promise'
)
