import fs from 'node:fs';

// Read only the main product's Windows IMG form. The saved page can contain a
// license key, so never print its contents or put it in command arguments.
const [pagePath, outputPath] = process.argv.slice(2);
const html = fs.readFileSync(pagePath, 'utf8');
const main = html.match(/<article\b[^>]*\bproduct-card-main\b[^>]*>([\s\S]*?)<\/article>/i)?.[1];
const form = main?.match(/<form\b[^>]*\bdownload-primary-form\b[^>]*>[\s\S]*?<\/form>/i)?.[0];
const attribute = (tag, name) => tag.match(new RegExp(`\\b${name}\\s*=\\s*["']([^"']*)["']`, 'i'))?.[1];
try {
  const start = form.match(/^<form\b[^>]*>/i)[0];
  if (attribute(start, 'action') !== '/download.php' || attribute(start, 'method')?.toLowerCase() !== 'post') throw Error();
  const defaults = JSON.parse(attribute(start, 'data-default-downloads').replace(/&quot;/g, '"').replace(/&amp;/g, '&'));
  const windows = defaults.windows;
  if (!Number.isSafeInteger(windows?.id) || windows.id < 1 || !/\bIMG\b/i.test(windows.caption)) throw Error();
  const inputs = [...form.matchAll(/<input\b[^>]*>/gi)].map(m => m[0]);
  const key = attribute(inputs.find(tag => attribute(tag, 'name') === 'activationKey') || '', 'value');
  if (!key || !/^[A-Za-z0-9-]+$/.test(key)) throw Error();
  fs.writeFileSync(outputPath, new URLSearchParams({activationKey: key, downloadId: String(windows.id)}).toString(), {mode: 0o600});
} catch {
  process.exitCode = 1;
}
