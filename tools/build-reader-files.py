"""Write the Markdown alternatives and sitemap linked by Mint's static HTML."""
import json
import re
import sys
from pathlib import Path
from xml.etree import ElementTree as ET

SOURCE = Path(__file__).resolve().parents[1] / 'docs'
ORIGIN = 'https://nonelinear.readthedocs.io'


def routes(node):
    if isinstance(node, list):
        for child in node:
            yield from routes(child)
    elif isinstance(node, dict):
        for field, value in node.items():
            if field == 'pages':
                for item in value:
                    if isinstance(item, str):
                        yield item
                    else:
                        yield from routes(item)
            else:
                yield from routes(value)


def main(output):
    if not (output / 'index.html').is_file():
        raise SystemExit('Pass the directory containing the exported index.html')
    sitemap = ET.Element('urlset', xmlns='http://www.sitemaps.org/schemas/sitemap/0.9')
    entries = ['# NoneLinear 技术文档', '', '> 境外完整版文档。以下为各页 Markdown 源文件。', '']
    for route in routes(json.loads((SOURCE / 'docs.json').read_text())['navigation']):
        source = next(p for ext in ('.mdx', '.md') if (p := SOURCE / (route + ext)).is_file())
        text = source.read_text()
        front, body = text.split('---\n', 2)[1:]
        title = re.search(r'^title:\s*(.+)$', front, re.M).group(1).strip('"\'')
        desc = re.search(r'^description:\s*(.+)$', front, re.M)
        desc = desc.group(1).strip('"\'') if desc else ''
        dest = output / (route + '.md')
        dest.parent.mkdir(exist_ok=True, parents=True)
        dest.write_text('# ' + title + '\n\n' + (desc + '\n\n' if desc else '') + body.lstrip())
        entries.append(f'- [{title}]({ORIGIN}/{route}.md)' + (f' — {desc}' if desc else ''))
        url = ET.SubElement(sitemap, 'url')
        ET.SubElement(url, 'loc').text = ORIGIN + ('/' if route == 'index' else f'/{route}/')
    (output / 'llms.txt').write_text('\n'.join(entries) + '\n')
    ET.ElementTree(sitemap).write(output / 'sitemap.xml', encoding='utf-8', xml_declaration=True)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
