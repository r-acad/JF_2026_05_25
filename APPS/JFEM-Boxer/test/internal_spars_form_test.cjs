'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../web/app.js'), 'utf8');
const start = source.indexOf('function collectParams(');
const end = source.indexOf('\n}', start);
assert(start >= 0 && end > start);

function collect(spars, title = 'Two-spar wing') {
  const schema = [
    {key: 'box.internal_spars', label: 'Stringers to turn into spars', kind: 'string'},
    {key: 'output.title', label: 'Model title', kind: 'string'}
  ];
  const fields = {'p-box.internal_spars': {value: spars}, 'p-output.title': {value: title}};
  const row = {classList: {add() {}, remove() {}}};
  const collectParams = vm.runInNewContext(source.slice(start, end + 2) + '\ncollectParams', {
    state: {schema, values: {}},
    document: {getElementById: id => id.startsWith('row-') ? row : fields[id]},
    JSON_TABLE_KINDS: new Set(),
    assertReserveFactorDraftFinished() {},
    readMaterialAllowables() {},
    assessmentPolicyParameters: () => ({})
  });
  return collectParams();
}

test('a blank internal spar selection leaves all stringers as stringers', () => {
  for (const value of ['', '   ']) assert.equal(collect(value)['box.internal_spars'], '');
});

test('explicit stringer numbers and ranges survive form collection', () => {
  assert.equal(collect('  2,4-5  ')['box.internal_spars'], '2,4-5');
});

test('required text fields still reject blanks', () => {
  assert.throws(() => collect('', '   '), /these fields need a value: Model title$/);
});
