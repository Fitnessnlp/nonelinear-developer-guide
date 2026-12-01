// Use the installed Mintlify renderer's slug rules, including Unicode punctuation.
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';
const { slugify, cleanHeadingId } = await import(pathToFileURL(process.argv[2]));
const titles = JSON.parse(fs.readFileSync(0, 'utf8'));
process.stdout.write(JSON.stringify(titles.map(title => cleanHeadingId(slugify(title)))));
