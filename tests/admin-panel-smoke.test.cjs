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
