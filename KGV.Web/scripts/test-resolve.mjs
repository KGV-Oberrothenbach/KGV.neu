// Node test-only resolution of the project's extensionless relative TS imports.
// Never replace a successful native resolution or redirect a bare package import.
import { registerHooks } from 'node:module';
import { existsSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { extname, relative, isAbsolute, sep } from 'node:path';
const webRoot = fileURLToPath(new URL('../', import.meta.url));
function inside(url) {
  if (url.protocol !== 'file:') return false;
  const rel = relative(webRoot, fileURLToPath(url));
  return rel !== '..' && !rel.startsWith('..' + sep) && !isAbsolute(rel) && !rel.split(sep).includes('node_modules');
}
registerHooks({resolve(specifier, context, nextResolve) {
  try { return nextResolve(specifier, context); }
  catch (error) {
    if (error.code !== 'ERR_MODULE_NOT_FOUND' || !context.parentURL || !/^\.{1,2}\//.test(specifier) || extname(specifier)) throw error;
    const parent = new URL(context.parentURL);
    const target = new URL(specifier, parent);
    if (!inside(parent) || !inside(target) || target.search || target.hash) throw error;
    const candidates = ['.ts', '.tsx', '.js', '.mjs'].map(ext => new URL(target.href + ext)).filter(url => inside(url) && existsSync(url) && statSync(url).isFile());
    if (candidates.length !== 1) throw error;
    return nextResolve(candidates[0].href, context);
  }
}});
