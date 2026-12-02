// Bundle locally so the remote Codex control panel never depends on a CDN.
import { build } from 'esbuild-wasm';
import { readFile, rename, rm, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';

const root = fileURLToPath(new URL('../', import.meta.url));
const outfile = resolve(root, 'public/vendor/glisse-ui.min.js');
const licenses = await Promise.all(['glisse', 'react', 'react-dom', 'scheduler'].map(async name =>
  name + '\n' + await readFile(resolve(root, 'node_modules', name, 'LICENSE'), 'utf8')
));
const result = await build({
  absWorkingDir: root,
  entryPoints: ['public/js/ui/liquid-glass.js'],
  outfile,
  write: false,
  bundle: true,
  minify: true,
  platform: 'browser',
  format: 'esm',
  target: ['chrome108', 'safari15.4', 'firefox115'],
  define: { 'process.env.NODE_ENV': '"production"' },
  legalComments: 'inline',
});
// An interrupted build must never leave a partially written module that
// browsers could load. Put notices in place before publishing the bundle.
const temporary = `${outfile}.${process.pid}.tmp`;
try {
  await writeFile(temporary, result.outputFiles[0].contents);
  await writeFile(resolve(root, 'public/vendor/glisse-ui.LICENSE.txt'), licenses.join('\n\n'));
  await rename(temporary, outfile);
} finally {
  await rm(temporary, { force: true });
}
