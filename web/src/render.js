// Renderer for Azure DevOps rich text (Markdown or legacy HTML) inside a WKWebView.
import MarkdownIt from 'markdown-it';
import { full as emoji } from 'markdown-it-emoji';
import katexPlugin from '@vscode/markdown-it-katex';
import mark from 'markdown-it-mark';
import sub from 'markdown-it-sub';
import sup from 'markdown-it-sup';
import container from 'markdown-it-container';
import katex from 'katex';
import hljs from 'highlight.js/lib/common';
import DOMPurify from 'dompurify';

const post = (name, body) => window.webkit?.messageHandlers?.[name]?.postMessage(body);

let ctx = { base: '', project: '', organization: '', mentions: {}, editableTasks: false };

function slug(s) { return s.trim().toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '-').replace(/^-|-$/g, ''); }

function taskLists(md) {
  // Marks "- [ ]" / "1. [x]" items with the source line so a tap can toggle the exact line in Markdown.
  md.core.ruler.after('inline', 'az-tasks', state => {
    const t = state.tokens;
    for (let i = 2; i < t.length; i++) {
      if (t[i].type !== 'inline' || t[i - 1].type !== 'paragraph_open' || t[i - 2].type !== 'list_item_open') continue;
      const m = /^\[([ xX])\]\s/.exec(t[i].content);
      if (!m) continue;
      const first = t[i].children[0];
      if (first && first.type === 'text') first.content = first.content.replace(/^\[[ xX]\]\s/, '');
      const box = new state.Token('html_inline', '', 0);
      const line = t[i].map ? t[i].map[0] : -1;
      box.content = '<input type="checkbox" class="task" data-line="' + line + '"' + (m[1] !== ' ' ? ' checked' : '') + '>';
      t[i].children.unshift(box);
      t[i - 2].attrJoin('class', 'task-item');
    }
  });
}

function azureRefs(md) {
  // @<GUID> mentions, #123 work items, !123 pull requests.
  md.core.ruler.push('az-refs', state => {
    for (const blk of state.tokens) {
      if (blk.type !== 'inline') continue;
      const out = [];
      let inLink = 0;
      for (const tok of blk.children) {
        if (tok.type === 'link_open') inLink++;
        if (tok.type === 'link_close') inLink--;
        // With html:true, markdown-it parses <GUID> as html_inline when the GUID starts with [a-fA-F].
        const prev = out[out.length - 1];
        const hm = !inLink && tok.type === 'html_inline' && prev?.type === 'text' && prev.content.endsWith('@')
          && /^<([0-9a-fA-F-]{36})>$/.exec(tok.content);
        if (hm) {
          prev.content = prev.content.slice(0, -1);
          if (!prev.content) out.pop();
          const h = new state.Token('html_inline', '', 0);
          h.content = mentionHTML(hm[1]);
          out.push(h);
          continue;
        }
        if (tok.type !== 'text' || inLink) { out.push(tok); continue; }
        const re = /@<([0-9a-fA-F-]{36})>|(^|[\s(])#(\d+)\b|(^|[\s(])!(\d+)\b/g;
        let last = 0, m;
        while ((m = re.exec(tok.content))) {
          const pre = m[2] ?? m[4] ?? '';
          const start = m.index + pre.length;
          if (start > last) out.push(text(state, tok.content.slice(last, start)));
          const h = new state.Token('html_inline', '', 0);
          if (m[1]) h.content = mentionHTML(m[1]);
          else if (m[3]) h.content = '<a class="ref wi" href="azdevops://workitem/' + m[3] + '">#' + m[3] + '</a>';
          else h.content = '<a class="ref pr" href="azdevops://pullrequest/' + m[5] + '">!' + m[5] + '</a>';
          out.push(h);
          last = re.lastIndex;
        }
        if (last === 0) { out.push(tok); continue; }
        if (last < tok.content.length) out.push(text(state, tok.content.slice(last)));
      }
      blk.children = out;
    }
  });
  function text(state, s) { const t = new state.Token('text', '', 0); t.content = s; return t; }
}

function esc(s) { return String(s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c])); }
function mentionHTML(guid) {
  const name = ctx.mentions[guid.toLowerCase()] || 'someone';
  return '<a class="mention" href="azdevops://identity/' + guid + '">@' + esc(name) + '</a>';
}

const md = new MarkdownIt({
  html: true, linkify: true, breaks: false, typographer: false,
  highlight(code, lang) {
    const l = (lang || '').toLowerCase();
    if (l === 'mermaid') return '<pre class="mermaid">' + esc(code) + '</pre>';
    if (l === 'math' || l === 'katex') {
      try { return '<div class="math-block">' + katex.renderToString(code, { displayMode: true, throwOnError: false }) + '</div>'; } catch { }
    }
    if (l === 'suggestion') return '<pre class="suggestion"><div class="suggestion-title">Suggested change</div><code>' + esc(code) + '</code></pre>';
    if (l && hljs.getLanguage(l)) {
      try { return '<pre class="hljs"><code>' + hljs.highlight(code, { language: l, ignoreIllegals: true }).value + '</code></pre>'; } catch { }
    }
    return '<pre class="hljs"><code>' + esc(code) + '</code></pre>';
  }
})
  .use(emoji).use(katexPlugin.default ?? katexPlugin, { throwOnError: false }).use(mark).use(sub).use(sup)
  .use(taskLists).use(azureRefs)
  .use(container, 'mermaid', { render: (t, i) => t[i].nesting === 1 ? '<pre class="mermaid">' : '</pre>' , content: true});

// Azure image size syntax: ![alt](url =500x250) or (url =500x)
// Every rewrite must preserve newline count so task checkbox data-line numbers stay accurate.
function preprocess(src) {
  return src
    .replace(/!\[([^\n\]]*)\]\([ \t]*(\S+?)[ \t]+=(\d*)x(\d*)[ \t]*\)/g, (_, alt, url, w, h) =>
      '<img src="' + esc(url) + '" alt="' + esc(alt) + '"' + (w ? ' width="' + w + '"' : '') + (h ? ' height="' + h + '"' : '') + '>')
    // ::: mermaid containers keep raw text (markdown-it-container would parse it as markdown).
    .replace(/^:::[ \t]*mermaid[ \t]*\r?\n([\s\S]*?\r?\n)?:::[ \t]*$/gm, (_, body) => '```mermaid\n' + (body || '') + '```');
}

const ALLOWED = { ADD_TAGS: ['details', 'summary', 'mark', 'ins', 'del', 'tt', 'font', 'center', 'small', 'big', 'u', 'input', 'video', 'math', 'semantics', 'mrow', 'mi', 'mo', 'mn', 'msup', 'msub', 'mfrac', 'annotation', 'svg', 'path'],
  ADD_ATTR: ['data-line', 'data-vss-mention', 'checked', 'color', 'open', 'target', 'aria-hidden', 'style'],
  // DOMPurify's default shape: it tests every non-URI-safe attribute (width, color, colspan…) against this, so bare values must pass.
  // azimg is deliberately absent: only rewriteDOM may create it, for Azure hosts.
  ALLOWED_URI_REGEXP: /^(?:(?:https?|mailto|tel|azdevops):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$))/i,
  FORBID_TAGS: ['script', 'iframe', 'object', 'embed', 'form'] };

function rewriteDOM(root) {
  // Images on Azure hosts need the PAT, which the native scheme handler adds.
  root.querySelectorAll('img').forEach(img => {
    const collapse = () => {
      const span = document.createElement('span');
      span.className = 'img-fallback';
      span.textContent = img.getAttribute('alt')?.trim() || 'Image';
      img.replaceWith(span);
      reportHeight();
    };
    img.addEventListener('load', reportHeight, { once: true });
    img.addEventListener('error', collapse, { once: true });
    const s = img.getAttribute('src') || '';
    if (!s) { collapse(); return; }
    if (/^https:\/\/([^/]+\.)?(dev\.azure\.com|visualstudio\.com)\//i.test(s)) img.setAttribute('src', 'azimg://' + s.slice(8));
    else if (img.complete && img.naturalWidth === 0) { collapse(); return; }
    img.setAttribute('loading', 'lazy');
  });
  // Legacy HTML mentions: <a data-vss-mention="version:2.0,GUID">@Name</a>
  root.querySelectorAll('a[data-vss-mention]').forEach(a => {
    const m = /version:2\.0,([0-9a-fA-F-]{36})/.exec(a.getAttribute('data-vss-mention'));
    if (m) { a.className = 'mention'; a.setAttribute('href', 'azdevops://identity/' + m[1]); }
  });
  root.querySelectorAll('a[href]').forEach(a => {
    const h = a.getAttribute('href');
    const u = currentOrgURL(h);
    if (!u) return;
    const wi = /\/_workitems\/edit\/(\d+)(?:\/|$)/i.exec(u.pathname); if (wi) a.setAttribute('href', 'azdevops://workitem/' + wi[1]);
    const pr = /\/pullrequest\/(\d+)(?:\/|$)/i.exec(u.pathname); if (pr) a.setAttribute('href', 'azdevops://pullrequest/' + pr[1]);
  });
  root.querySelectorAll('h1,h2,h3,h4,h5,h6').forEach(h => { if (!h.id) h.id = slug(h.textContent); });
  root.querySelectorAll('table').forEach(t => { const w = document.createElement('div'); w.className = 'table-wrap'; t.replaceWith(w); w.appendChild(t); });
  root.querySelectorAll('pre.suggestion').forEach(pre => {
    const title = pre.querySelector('.suggestion-title');
    if (!title) return;
    const w = document.createElement('div'); w.className = 'suggestion';
    pre.classList.remove('suggestion'); pre.replaceWith(w); w.append(title, pre);
  });
  // Only our task boxes may be inputs; legacy HTML could carry text fields.
  root.querySelectorAll('input').forEach(cb => { if (!cb.classList.contains('task')) { cb.remove(); return; } cb.type = 'checkbox'; cb.disabled = !ctx.editableTasks; });
}

function currentOrgURL(href) {
  if (!ctx.organization || !href) return null;
  try {
    const u = new URL(href);
    if (u.protocol !== 'https:') return null;
    const host = u.hostname.toLowerCase();
    if (host === 'dev.azure.com') {
      const seg = decodeURIComponent(u.pathname.split('/')[1] || '').toLowerCase();
      return seg === ctx.organization ? u : null;
    }
    return host === ctx.organization + '.visualstudio.com' ? u : null;
  } catch {
    return null;
  }
}

function toc(root) {
  root.querySelectorAll('p').forEach(p => {
    // markdown-it turns [[_TOC_]] into [[<em>TOC</em>]]
    if (!/^\[\[_?TOC_?\]\]$/.test(p.textContent.trim())) return;
    const ul = document.createElement('ul'); ul.className = 'toc';
    root.querySelectorAll('h1,h2,h3').forEach(h => {
      const li = document.createElement('li'); li.style.marginLeft = ((+h.tagName[1] - 1) * 12) + 'px';
      const a = document.createElement('a'); a.href = '#' + h.id; a.textContent = h.textContent; li.appendChild(a); ul.appendChild(li);
    });
    p.replaceWith(ul);
  });
}

let mermaidLoaded = null;
async function renderMermaid(root) {
  const nodes = root.querySelectorAll('pre.mermaid');
  if (!nodes.length) return;
  mermaidLoaded ??= new Promise((ok, fail) => { const s = document.createElement('script'); s.src = 'mermaid.min.js'; s.onload = ok; s.onerror = fail; document.head.appendChild(s); });
  try {
    await mermaidLoaded;
    window.mermaid.initialize({ startOnLoad: false, theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'default', securityLevel: 'strict' });
    await window.mermaid.run({ nodes });
  } catch (e) { nodes.forEach(n => n.classList.add('mermaid-error')); }
  reportHeight();
}

function reportHeight() { post('height', Math.ceil(document.getElementById('content').getBoundingClientRect().height)); }

// Splits highlighted HTML at newlines, closing and reopening the spans a line break falls inside
// (multi-line comments and strings). Each line keeps its trailing "\n" so copying the text is unchanged.
function splitLines(html) {
  const lines = [], open = [];
  let cur = '';
  for (const tok of html.split(/(<span[^>]*>|<\/span>|\n)/)) {
    if (!tok) continue;
    if (tok === '\n') {
      lines.push(cur + '</span>'.repeat(open.length) + '\n');
      cur = open.join('');
    } else {
      if (tok.startsWith('<span')) open.push(tok);
      else if (tok === '</span>') open.pop();
      cur += tok;
    }
  }
  if (cur.replace(/<[^>]*>/g, '')) lines.push(cur);
  return lines.length ? lines : [''];
}

window.AzRender = {
  render(opts) {
    ctx = {
      base: opts.base || '',
      project: opts.project || '',
      organization: (opts.organization || '').trim().toLowerCase(),
      mentions: Object.fromEntries(Object.entries(opts.mentions || {}).map(([k, v]) => [k.toLowerCase(), v])),
      editableTasks: !!opts.editableTasks
    };
    // Use the fenced-code highlighter directly: Markdown preprocessing would rewrite literal source.
    const raw = opts.sourceLanguage
      ? md.options.highlight(opts.text, hljs.getLanguage(opts.sourceLanguage) ? opts.sourceLanguage : 'plaintext')
      : opts.format === 'html' ? opts.text : md.render(preprocess(opts.text || ''));
    const el = document.getElementById('content');
    el.innerHTML = DOMPurify.sanitize(raw, ALLOWED);
    if (opts.sourceLanguage) {
      // One block per source line so long lines wrap (no sideways panning) and numbers stay aligned.
      const code = el.querySelector('pre code');
      const lines = splitLines(code.innerHTML);
      code.innerHTML = lines.map(l => '<span class="line">' + l + '</span>').join('');
      code.classList.add('numbered');
      code.style.setProperty('--gutter', String(lines.length).length + 'ch');
    } else {
      rewriteDOM(el); toc(el);
    }
    document.body.classList.toggle('compact', !!opts.compact);
    reportHeight();
    requestAnimationFrame(reportHeight);
    renderMermaid(el);
    return true;
  },
  measure() { reportHeight(); },
  // Exposed for unit tests: the HTML before DOM rewriting.
  toHTML(text) { return md.render(preprocess(text)); }
};

document.addEventListener('click', e => {
  const cb = e.target.closest('input.task');
  if (cb) { post('task', { line: +cb.dataset.line, checked: cb.checked }); return; }
  const a = e.target.closest('a[href]');
  if (!a) return;
  const h = a.getAttribute('href');
  if (h.startsWith('#')) return;
  e.preventDefault();
  post('link', a.href);
});
const ro = new ResizeObserver(reportHeight);
ro.observe(document.documentElement);
const contentEl = document.getElementById('content');
if (contentEl) ro.observe(contentEl);
