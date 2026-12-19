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

if (failures > 0) {
  process.exit(1);
}
