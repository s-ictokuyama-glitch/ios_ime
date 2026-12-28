import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { Evaluator, Lexer, Parser, data } from '@actions/expressions';
import { truthy } from '@actions/expressions/result';
import { parse } from 'yaml';

const workflow = parse(readFileSync(process.argv[2], 'utf8'));
assert.equal(workflow.on, 'workflow_dispatch');
const { tokens } = new Lexer(workflow.jobs.archive.if).lex();
const condition = new Parser(tokens, ['github'], []).parse();

const upstream = 's-ictokuyama-glitch/ios_ime';
const events = ['workflow_dispatch', 'push', 'pull_request', 'pull_request_target', 'release'];
let tests = 0;
let failures = 0;
for (const event_name of events) {
  for (const repository of [upstream, 'other/ios_ime', upstream + '-copy']) {
    const expected = event_name === 'workflow_dispatch' && repository === upstream;
    for (const isPrivate of [false, true]) {
      const event = { repository: { full_name: repository, private: isPrivate } };
      const github = { event_name, repository, event };
      const context = JSON.parse(JSON.stringify({ github }), data.reviver);
      const actual = truthy(new Evaluator(condition, context).evaluate());
      tests++;
      if (actual !== expected) {
        console.error(event_name, repository, { isPrivate, actual, expected });
        failures++;
      }
    }
  }
}
console.log({ tests, failures });
if (failures) process.exitCode = 1;
