// Use the same tracked Web test inventory in local QA and CI. No WPF or browser deployment.
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
const cwd = fileURLToPath(new URL('../', import.meta.url));
const groups = new Set(['all', 'security', 'serial', 'functional']);
const group = process.argv[2] ?? 'all';
if (!groups.has(group) || process.argv.length > 3) throw new Error('Invalid test group');
const git = spawnSync('git', ['ls-files', '-z', '--', '.'], { cwd, encoding:'utf8', windowsHide:true });
if (git.error || git.status !== 0) throw new Error('Cannot list tracked Web tests');
const paths = git.stdout.split('\0').filter(p => /\.test\.(?:mjs|ts)$/.test(p) && !p.includes('/node_modules/'));
const serial = p => p.includes('/serienbrief/') || p.includes('/serienbrief-');
const tests = paths.filter(p => group === 'all' || (group === 'security' && p.startsWith('security/')) || (group === 'serial' && serial(p)) || (group === 'functional' && !p.startsWith('security/') && !serial(p)));
if (!tests.length) throw new Error('No matching tracked tests');
console.log(`Web test files: ${tests.length} (${group})`);
const result = spawnSync(process.execPath, ['--import', './scripts/test-resolve.mjs', '--experimental-strip-types', '--test', ...tests], {cwd, stdio:'inherit', windowsHide:true});
if (result.error) throw new Error('Web test runner failed to start: ' + result.error.code);
process.exitCode = result.status ?? 1;
