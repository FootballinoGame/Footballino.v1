const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync('admin-panel-v1.html', 'utf8');
const ids = new Set([...html.matchAll(/\bid=["']([^"']+)["']/g)].map(m => m[1]));
const scripts = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)].map(m => m[1]).filter(s => s.trim());

test('admin panel has executable JavaScript syntax', () => {
  assert.ok(scripts.length > 0, 'expected at least one script');
  for (const script of scripts) new vm.Script(script);
});

test('all static getElementById references exist', () => {
  const refs = [...html.matchAll(/\$\(['"]([^'"]+)['"]\)/g)].map(m => m[1]);
  const missing = [...new Set(refs.filter(id => !ids.has(id)))];
  assert.deepEqual(missing, []);
});

test('inline click handlers resolve to declared functions', () => {
  const functions = new Set([...html.matchAll(/(?:async\s+)?function\s+([A-Za-z_$][\w$]*)\s*\(/g)].map(m => m[1]));
  const calls = [...html.matchAll(/onclick=["']([A-Za-z_$][\w$]*)\(/g)].map(m => m[1]);
  assert.deepEqual([...new Set(calls.filter(name => !functions.has(name)))], []);
});

test('critical admin sections and handlers are present', () => {
  for (const id of ['page-players','page-challenges','page-messenger','page-gameSettings','page-economy','page-audit']) {
    assert.ok(ids.has(id), 'missing section ' + id);
  }
  for (const name of ['editClub','adjustWallet','loadGameSettings','saveGameSettings','loadEconomy','loadAdminAudit']) {
    assert.match(html, new RegExp('function\\s+' + name + '\\s*\\('));
  }
});

test('admin panel does not expose match score editing controls', () => {
  assert.doesNotMatch(html, /(?:home_score|away_score|editMatchResult|setMatchScore)/i);
});

test('challenge dashboard uses Jalali date parsing and display', () => {
  const dashboard = fs.readFileSync('dashboard-v20-admin-challenges.html', 'utf8');
  assert.match(dashboard, /footballinoAdminParseJalaliInput/);
  assert.match(dashboard, /footballinoAdminJalaliDate\(c\.starts_at\)/);
  assert.match(dashboard, /inputmode="numeric" placeholder="۱۴۰۵/);
});


test('messenger dashboard JavaScript parses', () => {
  const dashboard = fs.readFileSync('dashboard-v20-admin-challenges.html', 'utf8');
  const blocks = [...dashboard.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)].map(m => m[1]).filter(x => x.trim());
  assert.ok(blocks.length > 0);
  for (const block of blocks) new vm.Script(block);
});

test('messenger reactions are unique per user and updated with upsert', () => {
  const dashboard = fs.readFileSync('dashboard-v20-admin-challenges.html', 'utf8');
  assert.match(dashboard, /onConflict:\s*'message_id,user_id'/);
  assert.match(dashboard, /messenger_post_reactions/);
  assert.match(dashboard, /messengerReactionLocks/);
  assert.match(dashboard, /messengerReactPost/);
});

test('messenger comments validate and insert under signed-in user', () => {
  const dashboard = fs.readFileSync('dashboard-v20-admin-challenges.html', 'utf8');
  assert.match(dashboard, /messengerAddPostComment/);
  assert.match(dashboard, /body.length>1000/);
  assert.match(dashboard, /user_id:messengerUserId,body/);
  assert.match(dashboard, /messengerCommentLocks/);
  const handler = dashboard.match(/async function messengerAddPostComment\(e,messageId\)\{[\s\S]*?\n\}/)?.[0] || '';
  assert.match(handler, /\.insert\(\{message_id:messageId,user_id:messengerUserId,body\}\)/);
  assert.doesNotMatch(handler, /\.select\(['"]id['"]\)\.single\(\)/);
});
