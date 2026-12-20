import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rendererPath = path.resolve(__dirname, '../../App/Resources/Renderer/render.js');
const require = createRequire(import.meta.url);

let JSDOM;
try {
  ({ JSDOM } = require('jsdom'));
} catch {
  ({ JSDOM } = require('/tmp/aztest/node_modules/jsdom'));
}

function createRenderer() {
  const dom = new JSDOM('<!doctype html><div id="content"></div>', {
    runScripts: 'outside-only',
    pretendToBeVisual: true,
    url: 'https://local.test/',
  });
  dom.window.ResizeObserver = class { observe() {} };
  dom.window.webkit = {
    messageHandlers: {
      height: { postMessage() {} },
      task: { postMessage() {} },
      link: { postMessage() {} },
    },
  };
  dom.window.eval(fs.readFileSync(rendererPath, 'utf8'));
  return dom;
}

let failures = 0;
function test(name, fn) {
  try {
    fn();
    console.log(`PASS: ${name}`);
  } catch (err) {
    failures++;
    console.error(`FAIL: ${name}`);
    console.error(err.stack || err);
  }
}

test('task checkbox data-line matches 0-based source line after mermaid, math, details, and sized images', () => {
  const md = [
    '::: mermaid',
    'graph TD',
    '  A --> B',
    ':::',
    '',
    '```math',
    'E = mc^2',
    '```',
    '',
    '$$',
    'a^2 + b^2 = c^2',
    '$$',
    '',
    '<details>',
    '<summary>More info</summary>',
    '',
    'Hidden body',
    '</details>',
    '',
    '![diagram](https://example.com/a.png =400x200)',
    '',
    '![multi',
    'line alt](',
    'https://example.com/b.png',
    '=300x150',
    ')',
    '',
    '- [ ] first task',
    '- [x] second task',
    '',
    '::: mermaid',
    'sequenceDiagram',
    '  Alice->>Bob: Hi',
    ':::',
    '',
    '- [ ] third task',
  ].join('\n');

  const lines = md.split('\n');
  const expected = lines
    .map((line, idx) => ({ line, idx }))
    .filter(({ line }) => /^- \[[ xX]\] /.test(line));

  const dom = createRenderer();
  dom.window.AzRender.render({ text: md, format: 'markdown', editableTasks: true });
  const doc = dom.window.document;
  assert.equal(doc.querySelectorAll('#content pre.mermaid').length, 2, 'mermaid blocks should render');
  assert.ok(doc.querySelector('#content details'), 'details block should render');
  assert.ok(doc.querySelector('#content img[width="400"][height="200"]'), 'single-line sized image should render');
  const boxes = [...doc.querySelectorAll('#content input.task')];

  assert.equal(boxes.length, expected.length, `expected ${expected.length} checkboxes, got ${boxes.length}`);
  boxes.forEach((box, i) => {
    const actualLine = Number(box.getAttribute('data-line'));
    assert.equal(
      actualLine,
      expected[i].idx,
      `checkbox #${i} (${expected[i].line}): expected data-line=${expected[i].idx}, got ${actualLine}`
    );
  });
});

test('cross-org links stay https while same-org and plain-text refs become azdevops://', () => {
  const md = [
    'Same org dev.azure.com WI: [same-wi](https://dev.azure.com/MyOrg/Proj/_workitems/edit/101)',
    'Same org visualstudio WI: [same-vs-wi](https://myorg.visualstudio.com/Proj/_workitems/edit/102)',
    'Same org PR: [same-pr](https://dev.azure.com/myorg/Proj/_git/Repo/pullrequest/201)',
    'Same org visualstudio PR: [same-vs-pr](https://MyOrg.visualstudio.com/Proj/_git/Repo/pullrequest/202)',
    'Other org dev.azure.com WI: [other-wi](https://dev.azure.com/otherorg/Proj/_workitems/edit/301)',
    'Other org visualstudio WI: [other-vs-wi](https://otherorg.visualstudio.com/Proj/_workitems/edit/302)',
    'Other org PR: [other-pr](https://dev.azure.com/otherorg/Proj/_git/Repo/pullrequest/401)',
    'Plain refs: #55 and !66',
  ].join('\n\n');

  const dom = createRenderer();
  dom.window.AzRender.render({ text: md, format: 'markdown', organization: 'myorg' });
  const links = Object.fromEntries(
    [...dom.window.document.querySelectorAll('#content a[href]')].map(a => [a.textContent, a.getAttribute('href')])
  );

  assert.equal(links['same-wi'], 'azdevops://workitem/101');
  assert.equal(links['same-vs-wi'], 'azdevops://workitem/102');
  assert.equal(links['same-pr'], 'azdevops://pullrequest/201');
  assert.equal(links['same-vs-pr'], 'azdevops://pullrequest/202');
  assert.equal(links['other-wi'], 'https://dev.azure.com/otherorg/Proj/_workitems/edit/301');
  assert.equal(links['other-vs-wi'], 'https://otherorg.visualstudio.com/Proj/_workitems/edit/302');
  assert.equal(links['other-pr'], 'https://dev.azure.com/otherorg/Proj/_git/Repo/pullrequest/401');
  assert.equal(links['#55'], 'azdevops://workitem/55');
  assert.equal(links['!66'], 'azdevops://pullrequest/66');

  // When no organization is provided, full URLs must not be rewritten to azdevops://.
  const domNoOrg = createRenderer();
  domNoOrg.window.AzRender.render({ text: '[no-org](https://dev.azure.com/myorg/Proj/_workitems/edit/999)', format: 'markdown' });
  const noOrgHref = domNoOrg.window.document.querySelector('#content a[href]')?.getAttribute('href');
  assert.equal(noOrgHref, 'https://dev.azure.com/myorg/Proj/_workitems/edit/999');
});

test('source keeps literal Markdown, multiline highlighting and non-selectable line numbers', () => {
  const dom = createRenderer();
  const render = opts => dom.window.AzRender.render(opts);
  const doc = dom.window.document;
  const text = 'let n = 1\n\n/* Hello\nworld */\n~~~\n![a](b =10x)\n';
  render({ text, sourceLanguage: 'swift' });
  const code = doc.querySelector('pre code');
  assert.equal(code.textContent, text);
  const lines = [...code.querySelectorAll('.line')];
  assert.equal(lines.length, 6);
  assert.deepEqual(lines.map(l => l.textContent), ['let n = 1\n', '\n', '/* Hello\n', 'world */\n', '~~~\n', '![a](b =10x)\n']);
  // The multi-line comment is split into one comment span per line.
  assert.ok(lines[2].querySelector('.hljs-comment') && lines[3].querySelector('.hljs-comment'));
  assert.ok(code.querySelector('.hljs-keyword'));
  assert.equal(doc.querySelector('img'), null);
  render({ text: '~~~swift\nlet n = 1\n~~~' });
  assert.equal(doc.querySelector('pre code .line'), null);
});

if (failures > 0) {
  process.exit(1);
}
