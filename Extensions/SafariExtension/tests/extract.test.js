const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const { JSDOM } = require("jsdom");
const Readability = require("@mozilla/readability").Readability;
const TurndownService = require("turndown");
const gfm = require("turndown-plugin-gfm").gfm;
const extract = require("../Resources/extract.js");

function run(file, url) {
  const html = fs.readFileSync(path.join(__dirname, "fixtures", file), "utf8");
  const dom = new JSDOM(html, { url });
  return extract(dom.window.document, url, { Readability, TurndownService, gfm });
}

function assertClean(r) {
  assert.ok(r, "extraction returned a result");
  assert.ok(!/<script|<style|<nav|<div/i.test(r.markdown), "no raw HTML left");
  assert.ok(!/\n{3,}/.test(r.markdown), "no triple blank lines");
}

test("paulgraham essay", () => {
  const r = run("paulgraham-greatwork.html", "https://paulgraham.com/greatwork.html");
  assertClean(r);
  assert.match(r.title, /How to Do Great Work/);
  assert.match(r.markdown, /The first step is to decide what to work on/);
  assert.ok(r.wordCount > 10000, `word count ${r.wordCount}`);
});

test("wikipedia article", () => {
  const r = run("wikipedia-sourdough.html", "https://en.wikipedia.org/wiki/Sourdough");
  assertClean(r);
  assert.match(r.title, /Sourdough/);
  assert.match(r.markdown, /lactic acid bacteria/i);
  assert.ok(r.wordCount > 2000, `word count ${r.wordCount}`);
  assert.ok(!/Jump to content/.test(r.markdown), "site chrome removed");
});

test("martin fowler bliki", () => {
  const r = run("martinfowler-bliki.html", "https://martinfowler.com/bliki/CircuitBreaker.html");
  assertClean(r);
  assert.match(r.title, /Circuit Breaker/);
  assert.match(r.markdown, /circuit breaker/i);
  assert.ok(r.wordCount > 500, `word count ${r.wordCount}`);
  assert.ok(/^#|^\w/.test(r.markdown));
});

test("rust release blog", () => {
  const r = run("rust-blog.html", "https://blog.rust-lang.org/2024/05/02/Rust-1.78.0/");
  assertClean(r);
  assert.match(r.title, /Rust 1\.78\.0/);
  assert.match(r.markdown, /rustup/);
  assert.ok(r.wordCount > 500, `word count ${r.wordCount}`);
});

test("non-article page returns null or minimal", () => {
  const dom = new JSDOM("<html><body><p>hi</p></body></html>", { url: "https://x.test/" });
  const r = extract(dom.window.document, "https://x.test/", { Readability, TurndownService, gfm });
  assert.ok(r === null || r.wordCount < 50);
});

test("substack linked image with commas in srcset URLs keeps the full image URL", () => {
  const cdn = "https://substackcdn.com/image/fetch/$s_!TXCo!,w_1456,c_limit,f_webp,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fabc_1400x400.png";
  const full = "https://substackcdn.com/image/fetch/$s_!TXCo!,f_auto,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fabc_1400x400.png";
  const para = "<p>" + "Retrieval systems are simpler than people think and most teams over-engineer them badly. ".repeat(12) + "</p>";
  const html = `<html><head><title>RAG</title></head><body><article><h1>RAG</h1>${para}
    <figure><a class="image-link" href="${full}"><picture>
      <source type="image/webp" srcset="${cdn.replace("w_1456", "w_424")} 424w, ${cdn} 1456w">
      <img src="${cdn.replace("w_1456", "w_424")}" srcset="${cdn.replace("w_1456", "w_424")} 424w, ${cdn} 1456w" alt="Flow diagram">
    </picture></a></figure>${para}${para}</article></body></html>`;
  const dom = new JSDOM(html, { url: "https://www.lighthousenewsletter.com/p/rag" });
  const r = extract(dom.window.document, "https://www.lighthousenewsletter.com/p/rag", { Readability, TurndownService, gfm });
  assertClean(r);
  assert.ok(r.markdown.includes(`![Flow diagram](${full})`), r.markdown.slice(0, 2000));
  assert.ok(!/^\[$/m.test(r.markdown), "no stray [ line");
  assert.ok(!r.markdown.includes("lighthousenewsletter.com/p/fl_"), "no URL broken at a comma");
});

test("headings with chrome-like classes (Substack's header-anchor-post) survive", () => {
  const para = "<p>" + "Most teams over-engineer retrieval when full-text search would do the job well enough. ".repeat(12) + "</p>";
  const html = `<html><head><title>RAG</title></head><body><article><h1>RAG</h1>${para}
    <h3 class="header-anchor-post">Recipe 1: The MVP</h3>${para}
    <h4 class="header-anchor-post">When to use</h4>${para}</article></body></html>`;
  const dom = new JSDOM(html, { url: "https://example.substack.com/p/rag" });
  const r = extract(dom.window.document, "https://example.substack.com/p/rag", { Readability, TurndownService, gfm });
  assertClean(r);
  assert.match(r.markdown, /^### Recipe 1: The MVP$/m);
  assert.match(r.markdown, /^#### When to use$/m);
});

test("section permalinks disappear and numbered sidenotes survive as separate text", () => {
  const url = "https://example.test/latency";
  const prose = "<p>" + "The rollout changed the distribution of request latency. ".repeat(12) + "</p>";
  const html = `<article><h1>Latency</h1>${prose}
    <h3 id="results"><a href="#results" aria-label="Permalink to this section">§</a>Results</h3>
    <p>It’s a SEV<sup id="fnref:1"><a href="#fn:1" role="doc-noteref">1</a></sup>, and the tail doubled.</p>
    <aside id="fn:1" role="doc-footnote"><p><a href="#fnref:1" role="doc-backlink">1</a>&nbsp;SEV means <em>Severity</em>.</p></aside>
    ${prose}</article>`;
  const dom = new JSDOM(html, { url });
  const result = extract(dom.window.document, url, { Readability, TurndownService, gfm });
  assertClean(result);
  assert.match(result.markdown, /^### Results$/m);
  assert.match(result.markdown, /^It’s a SEV \\\[1\\\], and the tail doubled\.$/m);
  assert.match(result.markdown, /^\\\[1\\\]\s+SEV means \*Severity\*\.$/m);
});

test("clipped contents retains nested links and the original heading IDs", () => {
  const url = "https://example.test/analytics";
  const prose = "<p>" + "The rollout changed the distribution of request latency. ".repeat(12) + "</p>";
  const html = `<article><h1>Analytics</h1><h2>Contents</h2>
    <ol style="list-style: none"><li><a href="#section-7">First</a>
      <ol><li><a href="#r%C3%A9sults">Detail</a></li></ol></li>
      <li><a href="${url}#second">Second</a>
        <ol><li><a href="#next-detail">Next detail</a></li></ol></li></ol>
    <h2 id="section-7" class="header-anchor-post">First</h2>${prose}
    <h3 id="résults">Detail</h3>${prose}
    <h2 id="second">Second</h2>${prose}
    <h3 id="next-detail">Next detail</h3>${prose}</article>`;
  const dom = new JSDOM(html, { url });
  const result = extract(dom.window.document, url, { Readability, TurndownService, gfm });
  assertClean(result);
  const contents = [
    "1.  [First](#section-7)",
    "    1.  [Detail](#r%C3%A9sults)",
    "2.  [Second](#second)",
    "    1.  [Next detail](#next-detail)",
  ];
  assert.ok(result.markdown.includes(contents.join("\n")), result.markdown);
  assert.match(result.markdown, /^## \[\]\(#section-7\) First$/m);
  assert.match(result.markdown, /^### \[\]\(#r%C3%A9sults\) Detail$/m);
  assert.match(result.markdown, /^## \[\]\(#second\) Second$/m);
  assert.match(result.markdown, /^### \[\]\(#next-detail\) Next detail$/m);
});

test("citations keep their note paragraph destinations and unrelated links", () => {
  const url = "https://example.test/analytics";
  const prose = "<p>" + "The rollout changed the distribution of request latency. ".repeat(12) + "</p>";
  const html = `<article><h1>Analytics</h1>${prose}
    <p>Evidence<sup><a href="#note-1">1</a>, <a href="${url}#note-2">2</a></sup>.
      <a href="https://elsewhere.test/#note-1">Another article</a></p>
    <h2>Notes</h2>
    <p><span id="note-1"><strong>1.</strong></span> First source.</p>
    <p id="note-2"><strong>2.</strong> Second source.</p>${prose}</article>`;
  const dom = new JSDOM(html, { url });
  const result = extract(dom.window.document, url, { Readability, TurndownService, gfm });
  assert.match(result.markdown, /Evidence\[1\]\(#note-1\), \[2\]\(#note-2\)/);
  assert.match(result.markdown, /\[Another article\]\(https:\/\/elsewhere\.test\/#note-1\)/);
  assert.match(result.markdown, /^\[\]\(#note-1\) \*\*1\.\*\* First source\.$/m);
  assert.match(result.markdown, /^\[\]\(#note-2\) \*\*2\.\*\* Second source\.$/m);
});

test("marked example keeps a distinct label above its supporting list", () => {
  const url = "https://example.test/analytics";
  const prose = "<p>" + "The rollout changed the distribution of request latency. ".repeat(12) + "</p>";
  const html = `<article><h1>Analytics</h1>${prose}<ul><li>
    <details><summary data-show="Show how"><span class="tag tag-example">Example</span> A chart shows the shift.</summary>
      <ul><li>Compare the <em>medians</em>.</li></ul></details>
    </li><li><span class="tag tag-example">Example</span> Standalone example in a list item.</li>
    <li>Example sentence with no badge.</li></ul>${prose}</article>`;
  const dom = new JSDOM(html, { url });
  const result = extract(dom.window.document, url, { Readability, TurndownService, gfm });
  assert.match(result.markdown, /^- +\[\]\(#deepwell-badge\)\*\*Example\*\* A chart shows the shift\.\n\n? {4}- +Compare the \*medians\*\.$/m);
  assert.match(result.markdown, /^- +\[\]\(#deepwell-badge\)\*\*Example\*\* Standalone example in a list item\.$/m);
  assert.match(result.markdown, /^- +Example sentence with no badge\.$/m);
});

test("any leading inline tag or badge span in a list item or disclosure keeps an explicit badge marker", () => {
  const url = "https://example.test/analytics";
  const prose = "<p>" + "The rollout changed the distribution of request latency. ".repeat(12) + "</p>";
  const html = `<article><h1>Analytics</h1>${prose}<ol>
    <li><span class="tag tag-solution">Solution</span> <strong>Enforcing governance:</strong> Push rules down.</li>
    <li><span class="badge badge-problem">Problem</span><strong>Context rot:</strong> Files go stale.</li>
    <li><details><summary><span class="pill">Étape 2</span></summary><ul><li>Check the <em>tail</em>.</li></ul></details></li>
    <li><span class="plain">Note</span> <strong>Regular lead-in:</strong> Not a badge span.</li>
    <li><span class="tag">Standalone</span></li>
  </ol>${prose}</article>`;
  const dom = new JSDOM(html, { url });
  const result = extract(dom.window.document, url, { Readability, TurndownService, gfm });
  assert.match(result.markdown, /^1\. +\[\]\(#deepwell-badge\)\*\*Solution\*\* \*\*Enforcing governance:\*\* Push rules down\.$/m);
  assert.match(result.markdown, /^2\. +\[\]\(#deepwell-badge\)\*\*Problem\*\* \*\*Context rot:\*\* Files go stale\.$/m);
  assert.match(result.markdown, /^3\. +\[\]\(#deepwell-badge\)\*\*Étape 2\*\*\n\n? {4}- +Check the \*tail\*\.$/m);
  assert.match(result.markdown, /^4\. +Note \*\*Regular lead-in:\*\* Not a badge span\.$/m);
  assert.match(result.markdown, /^5\. +Standalone$/m);
});
