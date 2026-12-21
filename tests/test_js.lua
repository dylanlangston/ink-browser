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

local rt = VM.new()
local v, err = VM.run(rt, 'result = 1 +;')
check(v == nil and err ~= nil, 'syntax errors are reported')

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
