const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const source = fs.readFileSync(
  path.join(__dirname, '../../lib/page/video/video_site_operations.dart'),
  'utf8',
);
const body = source.match(/const videoSiteOperationBody = r'''([\s\S]*?)''';/)[1];
const run = new Function(
  'expected', 'operation', 'payload', 'requestId', 'location', 'window',
  'document', 'DOMParser', 'fetch', body,
);
const watch = 'https://fixture.invalid/watch?v=42';

function commentDocument(rows, selector, id, groupSize) {
  const root = {
    id,
    innerHTML: JSON.stringify(rows),
    children: rows.flatMap(text => Array.from(
      { length: groupSize }, () => ({ cloneNode: () => text }),
    )),
  };
  return {
    querySelector: value => value === selector ? root : null,
    querySelectorAll: () => [],
    createElement() {
      const group = [];
      return {
        appendChild: node => group.push(node),
        querySelector: () => null,
        querySelectorAll: () => [
          { querySelector: value => value === 'a' ? { cloneNode: () => ({ textContent: 'Reader' }) } : null },
          { textContent: group[0] },
        ],
      };
    },
  };
}

for (const operation of ['comments', 'replies']) {
  test(`${operation} continue after a media document reload only if the snapshot matches`, async () => {
    const replies = operation === 'replies';
    const rows = Array.from({ length: 101 }, (_, n) => `Comment ${n}`);
    let calls = 0;
    async function read(window, options = {}, currentRows = rows) {
      const requestId = `request-${calls}`;
      const started = run(
        new URL(watch), operation, { ...options, id: replies ? '12' : undefined },
        requestId, { href: watch }, window, { querySelector: () => null },
        class {
          parseFromString() {
            return replies
              ? commentDocument(currentRows, 'div[id^="reply-start"]', 'reply-start-12', 2)
              : commentDocument(currentRows, '#comment-start', 'comment-start', 4);
          }
        },
        async url => {
          assert.match(url, replies ? /\/loadReplies\?id=12$/ : /\/loadComment\?id=42&/);
          calls++;
          return { ok: true, headers: new Headers(), text: async () => 'thread' };
        },
      );
      assert.equal(started.status, 'pending');
      const job = window.__breezeNativeVideoWork.jobs[requestId];
      for (let n = 0; job.pending && n < 100; n++) {
        await new Promise(resolve => setTimeout(resolve, 2));
      }
      assert.equal(job.pending, false);
      return job.result;
    }

    const first = await read({});
    assert.equal(first.status, 'ok');
    assert.equal(first.nextOffset, 100);
    assert.equal(calls, 1);
    const next = { offset: first.nextOffset, revision: first.revision };
    const restoredWindow = {};
    const restored = await read(restoredWindow, next);
    assert.equal(restored.status, 'ok');
    assert.equal(restored.revision, first.revision);
    assert.deepEqual(restored.items.map(item => item.text), ['Comment 100']);
    assert.equal(calls, 2);
    assert.equal((await read(restoredWindow, next)).status, 'ok');
    assert.equal(calls, 2);

    const changed = await read({}, next, ['New comment', ...rows]);
    assert.equal(changed.status, 'stale');
    assert.equal(calls, 3);
  });
}
