import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { parseHTML } from 'linkedom';

test('topic download requests the selected lesson once and preserves CSV cells', async () => {
  const { document } = parseHTML('<html><body><div id="toolbar"></div></body></html>');
  const data = {title: '우리 "주제"', students: [
    {className:'3학년 1반', studentNumber:'30101', studentName:'홍길동', answers:{T:'첫 줄,\n"다음 줄"', K:'=1+1'}, questions:'왜?\n어떻게?'}
  ]};
  let file, clicked = false;
  const window = {
    topicTitle: title => title,
    SupabaseService: {getClient: () => ({rpc: async (name, args) => {
      assert.equal(name, 'teacher_lesson_export');
      assert.equal(args.p_lesson, 'second');
      assert.equal(args.p_class, 'class2');
      return {data};
    }})}
  };
  // Supply browser interfaces missing from linkedom.
  const create = document.createElement.bind(document);
  document.createElement = tag => {
    const el = create(tag);
    if (tag === 'select') el.add = option => el.append(option);
    if (tag === 'a') el.click = () => { clicked = true; };
    return el;
  };
  function Option(label, value) {
    const option = create('option');
    option.textContent = label;
    option.value = value;
    return option;
  }
  const context = {window, document, Option, Blob, setTimeout: () => {}, URL: {
    createObjectURL: blob => {file = blob; return 'blob:test';}
  }};
  vm.runInNewContext(fs.readFileSync(new URL('../js/modules/teacherAdmin.js', import.meta.url), 'utf8'), context);
  const topic = {id:'second', title:'주제', number:2, project:'프로젝트', classes:[{id:'class2', label:'3학년 2반'}]};
  window.TeacherAdminModule.addActivityExport(document.querySelector('#toolbar'), topic);
  assert.equal(document.querySelectorAll('option').length, 2);
  document.querySelector('option[value="class2"]').selected = true;
  await document.querySelector('button').onclick();
  assert.equal(clicked, true);
  const csv = Buffer.from(await file.arrayBuffer()).toString('utf8');
  assert.ok(csv.startsWith('\uFEFF"학급","학번","학생 이름","활동 주제"'));
  assert.equal(csv.slice(csv.indexOf('\r\n') + 2),
    '"3학년 1반","30101","홍길동","우리 ""주제""","첫 줄,\n""다음 줄""","","","","\'=1+1","왜?\n어떻게?"');
});
