local VM = dofile('src/js/vm.lua')
local DOM = dofile('src/js/dom.lua')
local V = VM.V

local function fresh_install(html)
  local ctx = {
    files = {
      size = function()
        return #html
      end,
      read = function(_, _, offset, len)
        return html:sub(offset + 1, offset + len)
      end,
      remove = function() end,
    },
  }
  local doc = DOM.build(ctx, 'page.html', 'https://example.org/base/', {})
  local rt = VM.new()
  DOM.install(rt, doc)
  return rt, doc
end
local weak_doc
do
  local rt, doc = fresh_install('<html><body><main><p id="x">release</p></main></body></html>')
  weak_doc = setmetatable({ doc }, { __mode = 'v' })
  rt, doc = nil, nil
end
collectgarbage('collect')
collectgarbage('collect')
check(weak_doc[1] == nil, 'DOM.install does not pin the tree globally')
check(DOM.host_get == nil and DOM.host_set == nil, 'DOM.install keeps host bridges off the module table')
check(make_style == nil, 'DOM.install does not leak style helpers globally')

local function make_dom(html)
  local ctx = {
    files = {
      size = function()
        return #html
      end,
      read = function(_, _, offset, len)
        return html:sub(offset + 1, offset + len)
      end,
      remove = function() end,
    },
  }
  local doc = DOM.build(ctx, 'page.html', 'https://example.org/base/', {})
  local rt = VM.new()
  DOM.install(rt, doc)
  return rt, doc
end

local function run_js(html, src)
  local rt = make_dom(html)
  local ok, res, err = pcall(VM.run, rt, src)
  if not ok then
    return nil, type(res) == 'table' and V.to_string(rt, res.value or res) or tostring(res)
  end
  if res == nil and err then
    return nil, tostring(err)
  end
  local value = rawget(rt.global.props, 'result')
  if value == nil or value == V.UNDEF then
    return nil, 'no result'
  end
  return V.to_string(rt, value)
end

local function test(html, src, expected, label)
  local got, err = run_js(html, src)
  if got == nil and err then
    fail(label .. ': error ' .. tostring(err))
    return
  end
  if got ~= expected then
    fail(label .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(got))
  else
    check(true, label)
  end
end

local base = '<html><body><main>'

test(
  base .. '<svg><g><path d="M0 0"></path></g></svg><p id="after">After SVG</p></main></body></html>',
  "result = document.getElementById('after').textContent",
  'After SVG',
  'inline SVG children do not break later DOM nodes'
)

test(
  base .. '<div id="a" class="a b"></div></main></body></html>',
  [[
var e = document.getElementById('a');
var first = e.classList.contains('a');
e.classList.add('x', 'y');
e.classList.remove('a');
var mid = e.className;
var toggledOff = e.classList.toggle('y');
var toggledOn = e.classList.toggle('y');
var replaced = e.classList.replace('x', 'z');
var len = e.classList.length;
result = [first, mid, toggledOff, toggledOn, replaced, len, e.className].join('|');
]],
  'true|b x y|false|true|true|3|b z y',
  'classList add remove toggle replace'
)

test(
  base .. '<div id="d" class="p q"></div></main></body></html>',
  [[
var e = document.getElementById('d');
var value = e.classList.value;
e.classList.value = 'm n';
var item0 = e.classList.item(0);
var item5 = e.classList.item(5);
result = value + '|' + item0 + '|' + item5 + '|' + e.className;
]],
  'p q|m|null|m n',
  'classList value and item'
)

test(
  base .. '<div id="d" data-foo-bar="1"></div></main></body></html>',
  [[
var e = document.getElementById('d');
var old = e.dataset.fooBar;
e.dataset.longName = 'x';
var stored = e.getAttribute('data-long-name');
delete e.dataset.fooBar;
result = old + '|' + stored + '|' + String(e.hasAttribute('data-foo-bar')) + '|' + String(e.dataset.fooBar === undefined);
]],
  '1|x|false|true',
  'dataset get set delete'
)

test(
  base
    .. '<div id="root" class="wrap"><p class="x" data-k="v">a</p><span><p class="y">b</p></span></div></main></body></html>',
  [[
var root = document.getElementById('root');
var a = document.querySelector('div.wrap > p.x');
var b = document.querySelector('p[data-k="v"]');
var all = document.querySelectorAll('div p');
var comma = document.querySelectorAll('span, p.y');
var m1 = b.matches('div > p.x');
var m2 = b.matches('span p');
var c1 = b.closest('div.wrap') === root;
var c2 = b.closest('section') === null;
var names = [];
all.forEach(function (n) { names.push(n.textContent); });
result = [a === b, all.length, comma.length, m1, m2, c1, c2, all.item(0).textContent, names.join(',')].join('|');
]],
  'true|2|2|true|false|true|true|a|a,b',
  'selectors matches closest query NodeList'
)

test(
  base .. '<div id="p"><span id="s1">1</span>text<i id="i1">2</i></div></main></body></html>',
  [[
var p = document.getElementById('p');
var s1 = document.getElementById('s1');
var i1 = document.getElementById('i1');
var live = p.childNodes;
var before = live.length;
var extra = document.createElement('b');
p.appendChild(extra);
result = [p.firstElementChild.id, p.lastElementChild === extra, p.childElementCount, s1.nextElementSibling.id,
  i1.previousElementSibling.id, p.children.length, p.children.item(1).id, before, live.length,
  s1.nextSibling.nodeType, p.innerHTML.indexOf('<span') === 0].join('|');
]],
  's1|true|3|i1|s1|3|i1|3|4|3|true',
  'element traversal and live childNodes'
)

test(
  base .. '<div id="out"></div></main></body></html>',
  [[
var d = document.getElementById('out');
d.append('a', document.createElement('b'));
d.prepend('x');
var b = d.children[0];
b.before('1');
b.after('2');
var span = document.createElement('span');
span.textContent = 'z';
b.replaceWith(span);
var frag = document.createDocumentFragment();
frag.appendChild(document.createElement('i'));
frag.appendChild(document.createTextNode('t'));
d.appendChild(frag);
result = d.textContent + '|' + d.children.length + '|' + frag.childNodes.length;
]],
  'xa1z2t|2|0',
  'append prepend before after replaceWith fragment'
)

test(
  base
    .. '<div id="a"><p id="p">hi</p><span id="s1">1</span><span id="s2">2</span></div></main></body></html>',
  [[
var a = document.getElementById('a');
var p = document.getElementById('p');
var deep = a.cloneNode(true);
deep.querySelector('p').textContent = 'bye';
var shallow = a.cloneNode(false);
var detached = document.createElement('div');
var s1 = document.getElementById('s1');
var s2 = document.getElementById('s2');
result = [deep.querySelector('p').textContent, p.textContent, deep.querySelector('p') !== p,
  deep.childNodes.length, shallow.childNodes.length, shallow.id, a.contains(p), p.contains(a),
  (a.compareDocumentPosition(p) & 16) !== 0, (p.compareDocumentPosition(a) & 8) !== 0,
  (s1.compareDocumentPosition(s2) & 4) !== 0, (detached.compareDocumentPosition(a) & 1) !== 0].join('|');
]],
  'bye|hi|true|3|0|a|true|false|true|true|true|true',
  'cloneNode contains compareDocumentPosition'
)

test(
  base .. '<div id="root"><p id="a">A</p>text<p id="b">B</p></div></main></body></html>',
  [[
var root = document.getElementById('root');
var it = document.createNodeIterator(root, 0xFFFFFFFF, null, true);
var names = [];
var n;
while ((n = it.nextNode())) {
  if (n.nodeName !== '#text' || n.data !== 'text') names.push(n.nodeName);
}
var els = document.createNodeIterator(root, 1, null, true);
var ids = [];
while ((n = els.nextNode())) ids.push(n.id);
var filtered = document.createNodeIterator(root, 0xFFFFFFFF, function (x) {
  if (x.id === 'b') return 2;
  return 1;
}, true);
var fids = [];
while ((n = filtered.nextNode())) {
  if (n.id) fids.push(n.id);
}
var back = document.createNodeIterator(root, 0xFFFFFFFF, null, true);
back.nextNode();
var second = back.nextNode();
var prev = back.previousNode();
result = names.join(',') + '|' + ids.join(',') + '|' + fids.join(',') + '|' + second.id + '|' + prev.id;
]],
  'DIV,P,#text,P,#text|root,a,b|root,a|a|a',
  'NodeIterator traversal whatToShow filter'
)

test(
  base .. '<div id="root"><p id="a">A</p>text<p id="b">B</p></div></main></body></html>',
  [[
var root = document.getElementById('root');
var w = document.createTreeWalker(root, 1, null, true);
var out = [];
out.push(w.currentNode.id);
out.push(w.firstChild().id);
out.push(w.nextSibling().id);
out.push(w.parentNode().id);
out.push(w.firstChild().id);
out.push(w.nextNode().id);
out.push(w.previousNode().id);
out.push(String(w.firstChild() === null));
var w2 = document.createTreeWalker(root, 0xFFFFFFFF, {
  acceptNode: function (node) { return node.nodeType === 3 ? 3 : 1; }
}, true);
var a = w2.firstChild();
var b = w2.nextSibling();
result = out.join('|') + '|' + a.id + '|' + b.id;
]],
  'root|a|b|root|a|b|a|true|a|b',
  'TreeWalker traversal and filter'
)

test(
  base .. '<div id="root"><p id="p">Hello <b>World</b>!</p><p id="q">Second</p></div></main></body></html>',
  [[
var root = document.getElementById('root');
var p = document.getElementById('p');
var q = document.getElementById('q');
var r = document.createRange();
var initial = r.collapsed && r.startContainer === document && r.startOffset === 0 &&
  r.endContainer === document && r.commonAncestorContainer === document;
r.selectNodeContents(p);
var full = r.toString();
var frag = r.cloneContents();
var cloned = frag.childNodes.length + ':' + frag.textContent;
r.collapse(true);
var collapsed = r.collapsed && r.startOffset === 0;
var t1 = p.firstChild;
var t2 = p.childNodes[1].firstChild;
r.setStart(t1, 2);
r.setEnd(t2, 3);
var partial = r.toString();
r.selectNodeContents(q);
var sel = r.toString();
var ex = r.extractContents();
var after = q.textContent;
var r2 = document.createRange();
r2.selectNodeContents(p);
var span = document.createElement('span');
r2.surroundContents(span);
result = [initial, full, cloned, collapsed, partial, sel, ex.textContent, after,
  p.childNodes.length, p.firstChild.tagName, p.textContent].join('|');
]],
  'true|Hello World!|3:Hello World!|true|llo Wor|Second|Second||1|SPAN|Hello World!',
  'Range basic selection clone extract surround'
)

test(
  base .. '<div id="root"><p id="p">abc</p></div></main></body></html>',
  [[
var root = document.getElementById('root');
var p = document.getElementById('p');
var r = document.createRange();
r.selectNodeContents(p);
var c = document.createComment('m');
r.insertNode(c);
var marker = p.firstChild.nodeType === 8;
r.deleteContents();
var afterDelete = p.textContent;
r.setStartBefore(p);
r.setEndAfter(p);
var before = r.toString();
var r2 = r.cloneRange();
var cmp = r.compareBoundaryPoints(0, r2);
var q = document.createElement('p');
q.textContent = 'Hello';
root.appendChild(q);
var r3 = document.createRange();
r3.setStart(q.firstChild, 1);
r3.setEnd(q.firstChild, 4);
var ins = document.createTextNode('X');
r3.insertNode(ins);
result = [marker, afterDelete, before, cmp, r3.toString()].join('|');
]],
  'true|abc|abc|0|X',
  'Range insertNode deleteContents compareBoundaryPoints'
)

test(
  base .. '<div id="outer"><div id="inner"><button id="b">x</button></div></div></main></body></html>',
  [[
var outer = document.getElementById('outer');
var inner = document.getElementById('inner');
var b = document.getElementById('b');
var order = [];
outer.addEventListener('click', function () { order.push('oc'); }, true);
inner.addEventListener('click', function () { order.push('ic'); }, { capture: true });
inner.addEventListener('click', function () { order.push('ib'); });
b.addEventListener('click', function (e) { order.push('t1'); e.stopPropagation(); });
b.addEventListener('click', function () { order.push('t2'); });
var ev = new Event('click', { bubbles: true, cancelable: true });
b.dispatchEvent(ev);
var once = 0;
b.addEventListener('x', function () { once++; }, { once: true });
b.dispatchEvent(new Event('x'));
b.dispatchEvent(new Event('x'));
var imm = [];
b.addEventListener('y', function (e) { imm.push(1); e.stopImmediatePropagation(); });
b.addEventListener('y', function () { imm.push(2); });
b.dispatchEvent(new Event('y'));
result = order.join(',') + '|' + once + '|' + imm.length;
]],
  'oc,ic,t1,t2|1|1',
  'events capture bubble stop once immediate'
)

test(
  base .. '<div id="a"></div></main></body></html>',
  [[
var t = document.getElementById('a');
var ev = new CustomEvent('custom', { detail: 7, bubbles: true, cancelable: true });
var seen = 0;
var phase = 0;
var current = false;
t.addEventListener('custom', function (e) {
  seen = e.detail;
  phase = e.eventPhase;
  current = e.currentTarget === t && e.target === t;
  e.preventDefault();
});
var ok = t.dispatchEvent(ev);
var nonCancel = new Event('plain');
nonCancel.preventDefault();
result = [ev.type, ev.detail, ev instanceof Event, ev instanceof CustomEvent, ok,
  ev.defaultPrevented, seen, phase, current, nonCancel.defaultPrevented].join('|');
]],
  'custom|7|true|true|false|true|7|2|true|false',
  'Event and CustomEvent constructors'
)

test(
  base .. '<form><input id="in"><button id="btn">x</button></form></main></body></html>',
  [[
var i = document.getElementById('in');
var log = [];
i.addEventListener('focus', function () { log.push('f'); });
i.addEventListener('blur', function () { log.push('b'); });
i.focus();
var active = document.activeElement === i;
i.blur();
var body = document.activeElement === document.body;
var btn = document.getElementById('btn');
var clicked = 0;
btn.onclick = function () { clicked++; };
btn.click();
result = log.join(',') + '|' + active + '|' + body + '|' + clicked;
]],
  'f,b|true|true|1',
  'focus blur activeElement onclick property'
)

test(
  base
    .. '<form id="f"><input id="cb" type="checkbox"><input id="r1" type="radio" name="r" value="1"><input id="r2" type="radio" name="r" value="2"></form></main></body></html>',
  [[
var cb = document.getElementById('cb');
var r1 = document.getElementById('r1');
var r2 = document.getElementById('r2');
var kinds = [];
cb.addEventListener('input', function () { kinds.push('in'); });
cb.addEventListener('change', function () { kinds.push('ch'); });
cb.click();
var checked = cb.checked;
r2.checked = true;
var first = r1.checked;
r1.checked = true;
result = [checked, kinds.join(','), first, r1.checked, r2.checked].join('|');
]],
  'true|in,ch|false|true|false',
  'checkbox click and radio group state'
)

local form_html = base
  .. [[<form id="f" action="/go" method="post">
<input id="name" name="name" required minlength="2" maxlength="5">
<input id="email" name="email" type="email">
<input id="url" name="url" type="url">
<input id="num" name="num" type="number" min="1" max="10" step="2">
<input id="pat" name="pat" pattern="[a-z]{3}">
<textarea id="ta" name="ta" required>hi</textarea>
<select id="sel" name="sel"><option value="a">A</option><option value="b" selected>B</option></select>
<select id="msel" name="msel" multiple><option value="x" selected>X</option><option value="y">Y</option><option value="z" selected>Z</option></select>
<input id="cb" name="cb" type="checkbox" value="yes" checked>
<button id="sub" type="submit" name="go" value="ok" formaction="/alt" formmethod="get" formnovalidate>Go</button>
</form></main></body></html>]]

test(
  form_html,
  [[
var f = document.getElementById('f');
result = [f.elements.length, f.length, f.elements.name.id, f.elements.missing === null,
  f.elements[0] === document.getElementById('name'), f.method, f.noValidate].join('|');
]],
  '10|10|name|true|true|post|false',
  'form elements collection and reflected properties'
)

test(
  form_html,
  [[
var n = document.getElementById('name');
var e = document.getElementById('email');
var u = document.getElementById('url');
var num = document.getElementById('num');
var p = document.getElementById('pat');
var invalid = 0;
n.addEventListener('invalid', function () { invalid++; });
var before = n.checkValidity();
var beforeFlags = n.validity.valueMissing + ':' + n.validity.valid;
n.value = 'a';
var short = n.validity.tooShort && !n.checkValidity();
n.value = 'abc';
var maxOk = n.checkValidity();
n.value = 'abcdef';
var long = n.validity.tooLong;
n.value = 'abc';
e.value = 'bad';
var badEmail = !e.checkValidity();
e.value = 'a@b.co';
var goodEmail = e.checkValidity();
u.value = 'not a url';
var badUrl = !u.checkValidity();
u.value = 'https://example.org/x';
var goodUrl = u.checkValidity();
num.value = 'abc';
var badNumber = num.validity.badInput;
num.value = '0';
var under = num.validity.rangeUnderflow;
num.value = '12';
var over = num.validity.rangeOverflow;
num.value = '4';
var stepBad = num.validity.stepMismatch;
num.value = '3';
var numOk = num.checkValidity();
p.value = 'abc';
var patOk = p.checkValidity();
p.value = 'ABCD';
var patBad = !p.checkValidity();
n.setCustomValidity('bad');
var custom = n.validity.customError && !n.checkValidity();
var msg = n.validationMessage;
n.setCustomValidity('');
result = [before, beforeFlags, invalid, short, maxOk, long, badEmail, goodEmail, badUrl,
  goodUrl, badNumber, under, over, stepBad, numOk, patOk, patBad, custom, msg,
  n.validationMessage, n.willValidate].join('|');
]],
  'false|true:false|3|true|true|true|true|true|true|true|true|true|true|true|true|true|true|true|bad||true',
  'element constraint validation flags and events'
)

test(
  form_html,
  [[
var f = document.getElementById('f');
var n = document.getElementById('name');
var sub = document.getElementById('sub');
var before = f.checkValidity();
var action = sub.formAction;
var method = sub.formMethod;
var novalidate = sub.formNoValidate;
sub.formMethod = 'POST';
var lowered = sub.formMethod;
sub.formAction = 'https://other.test/send?x=1';
var changed = sub.formAction;
result = [before, action, method, novalidate, lowered, changed, typeof f.submit, typeof f.requestSubmit].join('|');
]],
  'false|https://example.org/alt|get|true|post|https://other.test/send?x=1|function|function',
  'form action method novalidate properties'
)

test(
  form_html,
  [[
var f = document.getElementById('f');
var n = document.getElementById('name');
var sub = document.getElementById('sub');
var count = 0;
var submitter = null;
f.addEventListener('submit', function (e) {
  count++;
  if (!submitter) submitter = e.submitter;
  e.preventDefault();
});
sub.click();
var afterClick = count;
f.requestSubmit();
var afterInvalid = count;
n.value = 'abc';
f.requestSubmit();
var afterValid = count;
f.submit();
var afterSubmit = count;
var resetSeen = 0;
f.addEventListener('reset', function () { resetSeen++; }, { once: true });
n.value = 'zz';
var cb = document.getElementById('cb');
cb.checked = false;
f.reset();
var afterReset = n.value + ':' + cb.checked;
var cancelReset = false;
f.addEventListener('reset', function (e) { e.preventDefault(); });
n.value = 'keep';
f.reset();
cancelReset = n.value === 'keep';
result = [afterClick, afterInvalid, afterValid, afterSubmit, resetSeen, afterReset,
  submitter === sub, cancelReset].join('|');
]],
  '1|1|2|2|1|:true|true|true',
  'form submit requestSubmit reset validation'
)

test(
  form_html,
  [[
var f = document.getElementById('f');
document.getElementById('name').value = 'abc';
var fd = new FormData(f);
var fromForm = [fd.get('name'), fd.get('ta'), fd.get('sel'), fd.getAll('msel').join(','),
  fd.has('cb'), String(fd.get('go') === null), fd.entries().length].join('|');
var x = new FormData();
x.append('a', '1');
x.append('a', '2');
x.set('a', '3');
x.append('b', '4');
x.delete('b');
var seen = [];
x.forEach(function (v, k) { seen.push(k + '=' + v); });
result = fromForm + '|' + x.get('a') + '|' + x.getAll('a').length + '|' + x.has('b') + '|' + seen.join(',') + '|' + x.get('none');
]],
  'abc|hi|b|x,z|true|true|10|3|1|false|a=3|null',
  'FormData basic methods and form collection'
)

test(
  form_html,
  [[
var f = document.getElementById('f');
var sel = document.getElementById('sel');
var msel = document.getElementById('msel');
var initial = [sel.value, sel.selectedIndex, sel.options.length, msel.value, msel.selectedOptions.length].join('|');
sel.selectedIndex = 0;
msel.options[1].selected = true;
var changed = [sel.value, sel.selectedIndex, msel.selectedOptions.length, msel.options[1].selected, msel.options[0].selected].join('|');
sel.value = 'b';
var byValue = sel.value + ':' + sel.selectedIndex;
var ta = document.getElementById('ta');
ta.value = 'changed';
var dv = ta.defaultValue;
var defCheck = document.getElementById('cb').defaultChecked;
result = initial + '|' + changed + '|' + byValue + '|' + dv + '|' + ta.value + '|' + defCheck;
]],
  'b|1|2|x|2|a|0|3|true|true|b:1|hi|changed|true',
  'select multi-select option state and defaultValue'
)

test(
  base .. '<div id="out"></div></main></body></html>',
  [[
var table = document.createElement('table');
var cap = table.createCaption();
cap.textContent = 'Cap';
var head = table.createTHead();
var hrow = head.insertRow(-1);
var hcell = hrow.insertCell(-1);
hcell.textContent = 'H';
var body = document.createElement('tbody');
table.appendChild(body);
var r1 = body.insertRow(-1);
var c1 = r1.insertCell(-1);
var c2 = r1.insertCell(-1);
c1.colSpan = 2;
c1.rowSpan = 3;
var foot = table.createTFoot();
var frow = foot.insertRow(0);
var clone = c1.cloneNode(true);
clone.colSpan = 2;
var same = table.createCaption() === cap && table.createTHead() === head && table.createTFoot() === foot;
var indexes = [hrow.rowIndex, hcell.cellIndex, r1.rowIndex, r1.sectionRowIndex, c1.cellIndex, c2.cellIndex,
  table.rows.length, table.rows[0] === hrow, table.rows[1] === r1, table.rows[2] === frow,
  table.tBodies.length, table.caption === cap, table.tHead === head, table.tFoot === foot,
  c1.colSpan, c1.rowSpan, c1.getAttribute('colspan'), clone.getAttribute('rowspan'),
  clone.colSpan].join('|');
table.insertRow(1);
var inserted = table.rows.length + ':' + table.rows[1].parentNode.tagName;
table.deleteRow(1);
var deleted = table.rows.length;
r1.deleteCell(1);
var cells = r1.cells.length;
r1.insertCell(0).textContent = 'I';
var firstCell = r1.cells[0].textContent + ':' + r1.cells.length;
table.deleteCaption();
table.deleteTHead();
table.deleteTFoot();
result = [cap.tagName, same, indexes, inserted, deleted, cells,
  firstCell, String(table.caption === null), String(table.tHead === null),
  String(table.tFoot === null)].join('~');
]],
  'CAPTION~true~0|0|1|0|0|1|3|true|true|true|1|true|true|true|2|3|2|3|2~4:TBODY~3~1~I:2~true~true~true',
  'table caption sections rows cells spans clone'
)

test(
  base
    .. '<table id="t"><tbody id="tb"><tr id="r"><td id="c">x</td></tr></tbody></table></main></body></html>',
  [[
var t = document.getElementById('t');
var tb = document.getElementById('tb');
var r = document.getElementById('r');
var c = document.getElementById('c');
var empty = document.createElement('table');
var r0 = empty.insertRow();
var first = [empty.tBodies.length, r0.rowIndex, r0.sectionRowIndex, empty.rows.length].join('|');
empty.insertRow(-1);
empty.deleteRow(-1);
var nested = document.createElement('table');
var outer = document.createElement('table');
var orow = outer.insertRow();
var cell = orow.insertCell();
cell.appendChild(nested);
nested.insertRow();
var inner = document.createElement('div');
inner.appendChild(t);
result = [t.rows.length, tb.rows.length, r.rowIndex, r.sectionRowIndex, c.cellIndex,
  first, outer.rows.length, nested.rows.length, inner.firstChild.id].join('|');
]],
  '1|1|0|0|0|1|0|0|1|1|1|t',
  'table insertRow on empty table and nested table rows'
)

test(
  base .. '<iframe id="fr"></iframe><div id="out"></div></main></body></html>',
  [[
var svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
var grad = document.createElementNS('http://www.w3.org/2000/svg', 'linearGradient');
var pref = document.createElementNS('http://ns.example.com/', 'p:local');
var frame = document.getElementById('fr');
result = [svg.namespaceURI, svg.tagName, typeof svg.createSVGRect, grad.localName,
  grad.tagName, pref.prefix, pref.localName, pref.namespaceURI,
  typeof frame.getSVGDocument, frame.getSVGDocument() === null].join('|');
]],
  'http://www.w3.org/2000/svg|svg|function|linearGradient|linearGradient|p|local|http://ns.example.com/|function|true',
  'SVG namespace createElementNS getSVGDocument basics'
)

test(
  base
    .. '<div id="root"><div id="a"><i id="x"></i></div><p id="b"></p></div><ul id="list"><li>1</li></ul></main></body></html>',
  [[
var root = document.getElementById('root');
var w = document.createTreeWalker(root, 1, null, true);
var first = w.firstChild().id;
var child = w.firstChild().id;
var noNext = w.nextSibling() === null;
w.parentNode();
var sib = w.nextSibling().id;
var list = document.getElementsByTagName('li');
var tagBefore = list.length;
document.getElementById('list').appendChild(document.createElement('li'));
var tagAfter = list.length;
var text = document.createTextNode('hello');
root.appendChild(text);
var right = text.splitText(2);
result = [first, child, noNext, sib, tagBefore, tagAfter, text.data, right.data, text.nextSibling === right].join('|');
]],
  'a|x|true|b|1|2|he|llo|true',
  'TreeWalker sibling boundary getElementsByTagName live splitText'
)

test(
  base .. '<div id="root"><p id="p">abc</p><p id="q">q</p></div></main></body></html>',
  [[
var root = document.getElementById('root');
var p = document.getElementById('p');
var q = document.getElementById('q');
var r = document.createRange();
r.selectNodeContents(p);
p.parentNode.removeChild(p);
var removed = r.collapsed && r.startContainer === root && r.startOffset === 0;
var b = document.createElement('button');
var order = [];
b.addEventListener('x', function () { order.push('bubble'); });
b.addEventListener('x', function () { order.push('cap'); }, true);
b.dispatchEvent(new Event('x'));
document.getElementById('root').appendChild(b);
result = [removed, order.join(','), q.textContent].join('|');
]],
  'true|cap,bubble|q',
  'Range removal adjustment and target capture order'
)
