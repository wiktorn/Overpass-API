import html.parser
import urllib.request
import json
import sys

url = "http://dev.overpass-api.de/releases/"
skip_prefixes = (
    'v0.6', 'beta', 'v0.7.1', 'v0.7.2', 'v0.7.3', 'v0.7.4', 'v0.7.50', 'v0.7.52',
    'v0.7.54.11',  # invalid CRC in archive
    'v0.7.51',  # no autoconf
    'v0.7.61',  # os incompatibility
)


class VersionFinder(html.parser.HTMLParser):
    def error(self, message):
        raise RuntimeError(message)

    def __init__(self):
        super().__init__()
        self.versions = []

    def handle_starttag(self, tag, attrs):
        if attrs:
            href = dict(attrs).get('href')
            if tag == 'a' and href and href.startswith('osm-3s'):
                version = href[len('osm-3s_'):-len('.tar.gz')]
                self.versions.append(version)


def version_key(version):
    if version == 'latest':
        return (float('inf'),)
    return tuple(int(part) for part in version.lstrip('v').split('.'))


def versions_to_build():
    parser = VersionFinder()
    response = urllib.request.urlopen(url)
    data = response.read().decode(response.headers.get_content_charset())
    parser.feed(data)

    return list(sorted([
        version for version in parser.versions
        if version != 'v0.7'
        and not any(version.startswith(skip_prefix) for skip_prefix in skip_prefixes)
    ], key=version_key))


if __name__ == '__main__':
    versions = versions_to_build()
    if len(sys.argv) > 1 and sys.argv[1]:
        min_key = version_key(sys.argv[1])
        filter_predicate = lambda x: version_key(x) > min_key
    else:
        filter_predicate = lambda x: True
    github_matrix = {
        "include": [{"version": v} for v in versions if filter_predicate(v)]
    }
    print(json.dumps(github_matrix, indent=None))
