#!/usr/bin/env bash
# Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
# Content-addressed image reuse, shared by every VANTAGE module that builds
# container images. System/MUUUUI/deploy/vantage-image.sh is the canonical copy;
# every product repository keeps an identical copy (tests/test_image_reuse.py).
#
# A module builds an image with this helper instead of plain `docker build`:
#
#   bash vantage-image.sh build [docker build arguments...]
#   (or source it and call vantage_image_build ...)
#
# The helper computes the image's content fingerprint: exactly what goes into
# the image, i.e. the Dockerfile, the build arguments it uses, the target,
# the platform, the named build contexts it reads and the files of the build
# context that its COPY/ADD/RUN --mount instructions take (after .dockerignore).
# Files the image never receives (installers, VERSION/version.json when not
# copied, docs, tests) are not part of it. If an image with that fingerprint
# exists locally (<repository>:fp-<24 hex>, label net.vantage.image.fingerprint)
# it is reused: a thin build `FROM <repository>:fp-<24 hex>` applies the current
# labels (the release version) and tags, and runs the image's version layer.
# Otherwise the image is built normally and also tagged and labelled with its
# fingerprint for the next update.
#
# The version layer. A program that must report its release reads a version
# file in the image. Put the instructions that bring the version into the image
# at the end of the target stage, after the line
#
#   # vantage-image: version layer
#
# They are executed on every build, also when the rest of the image is reused,
# so the image always carries the current version. Files that only the version
# layer copies, and build arguments that only it uses, are not part of the
# fingerprint; a file that the rest of the image also copies counts with its
# version strings (N.N.N...) masked. The version layer must declare its own ARG
# lines. Nothing before it may derive content from a version string (compile it
# into a binary, bundle it): such a file must not be copied by the version layer.
#
# Rebuilds: --no-cache, --pull or VANTAGE_IMAGE_REBUILD=1 always build (and
# label the result for later reuse). VANTAGE_IMAGE_MAX_AGE_DAYS=N rebuilds a
# reusable image older than N days (default 0: no age limit). --secret, --ssh,
# --output/--push and stdin or remote contexts are built without reuse.
#
# Other commands:
#   vantage-image.sh fingerprint [docker build arguments...]   print the fingerprint
#   vantage-image.sh reuse --fingerprint FP [docker build arguments...]
#       reuse only (exit 0), or exit 3 when no image with FP exists; for images
#       whose context is produced by an expensive step that FP already covers
#   vantage-image.sh build --fingerprint FP [docker build arguments...]
#       as build, with a fingerprint computed by the caller (same use)
#   vantage-image.sh tree-fingerprint HEADER DIR IGNORE_REGEX NORMALISED BUILD_ARGS...
#       fingerprint of a staged directory: paths, modes, links and contents,
#       without the paths matching IGNORE_REGEX (extended regex on ./relative
#       paths of plain files); the files listed in NORMALISED (space separated
#       ./relative paths) count with MAJOR.RELEASE.YYYYMMDDHHMM masked (VAPT)
#
# VANTAGE_IMAGE_DOCKER is the Docker command (default: docker).

vantage_image_tree_fingerprint() {
    local header="$1" stage="$2" ignore="${3:-^$}" normalised="$4"
    shift 4
    [[ -d "$stage" ]] || { echo "fingerprint: no staged context at $stage" >&2; return 2; }
    (
        set -o pipefail
        cd -- "$stage" || exit 2
        printf '%s\n' "$header"
        printf 'arg %s\n' "$@"
        # Paths, modes and link targets.
        find . -mindepth 1 \( -type f -o -type d -o -type l \) -printf '%p\t%y %m -> %l\n' | LC_ALL=C sort |
            IGNORE="$ignore" awk -F '\t' '!($2 ~ /^f / && $1 ~ ENVIRON["IGNORE"])'
        # Contents: one sha256sum over every plain file, then the normalised files.
        local -a skip=() file
        for file in $normalised; do skip+=(! -path "$file"); done
        find . -type f "${skip[@]}" -print0 | grep -zvE "$ignore" |
            LC_ALL=C sort -z | xargs -0 -r sha256sum --
        for file in $normalised; do
            [[ -f "$file" ]] || continue
            printf '%s  %s (normalised)\n' \
                "$(sed -E 's/[0-9]+\.[0-9]+\.[0-9]{12}/<version>/g' -- "$file" | sha256sum | cut -c1-64)" "$file"
        done
    ) | sha256sum | cut -c1-64
}

vantage_image__python() {
    python3 -I - "$@" <<'PYTHON'
import datetime
import hashlib
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile

FORMAT = 'vantage-image-fingerprint v1'
LABEL = 'net.vantage.image.fingerprint'
MARKER = re.compile(r'^\s*#\s*vantage-image:\s*version layer\s*$', re.IGNORECASE)
VERSION = re.compile(rb'[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)*')
# docker build options that take a value; every other option is a switch.
VALUED = {'-f', '--file', '-t', '--tag', '--label', '--build-arg', '--build-context', '--target',
          '--platform', '--progress', '--builder', '--network', '--cache-from', '--cache-to',
          '--secret', '--ssh', '--iidfile', '--metadata-file', '-o', '--output', '--add-host',
          '--shm-size', '--ulimit', '--annotation', '--attest', '--provenance', '--sbom', '--allow',
          '--cgroup-parent', '--call', '--isolation', '--memory', '-m', '--memory-swap',
          '--cpu-shares', '-c', '--cpuset-cpus', '--cpuset-mems', '--cpu-period', '--cpu-quota',
          '--security-opt', '--no-cache-filter', '--build-arg-file', '--squash-from'}
# Options with no effect on the image's content.
NEUTRAL = {'--progress', '--builder', '--network', '--cache-from', '--cache-to', '--iidfile',
           '--metadata-file', '--add-host', '--shm-size', '--ulimit', '--cgroup-parent', '--isolation',
           '--memory', '-m', '--memory-swap', '--cpu-shares', '-c', '--cpuset-cpus', '--cpuset-mems',
           '--cpu-period', '--cpu-quota', '--security-opt', '-q', '--quiet', '--rm', '--force-rm', '--load'}
NO_REUSE = {'--secret', '--ssh', '-o', '--output', '--push', '--call', '--check'}
REBUILD = {'--no-cache', '--pull'}


def say(message):
    print(f'[vantage-image] {message}', file=sys.stderr, flush=True)


def docker():
    return shlex.split(os.environ.get('VANTAGE_IMAGE_DOCKER') or 'docker')


class Unsupported(Exception):
    """The arguments cannot be fingerprinted; build without reuse."""


def parse(arguments):
    options, positional = [], []
    index = 0
    while index < len(arguments):
        argument = arguments[index]
        if argument == '--':
            positional.extend(arguments[index + 1:])
            break
        if argument.startswith('-') and argument != '-':
            name, equals, value = argument.partition('=')
            if not equals and name in VALUED:
                if index + 1 >= len(arguments):
                    raise SystemExit(f'[vantage-image] {name} needs a value')
                index += 1
                value = arguments[index]
            options.append((name, value if (equals or name in VALUED) else None))
        else:
            positional.append(argument)
        index += 1
    if len(positional) != 1:
        raise SystemExit('[vantage-image] docker build needs exactly one context')
    return options, positional[0]


def values(options, *names):
    return [value for name, value in options if name in names]


def build_args(options):
    result = {}
    for item in values(options, '--build-arg'):
        name, equals, value = item.partition('=')
        result[name] = value if equals else os.environ.get(name, '')
    return result


def instructions(text):
    """Logical Dockerfile instructions as (line index, keyword, text);
    comments that are version-layer markers are returned as ('MARKER')."""
    lines = text.splitlines()
    result, index = [], 0
    while index < len(lines):
        line = lines[index]
        if MARKER.match(line):
            result.append((index, 'MARKER', ''))
            index += 1
            continue
        stripped = line.strip()
        if not stripped or stripped.startswith('#'):
            index += 1
            continue
        start, parts = index, [line]
        while parts[-1].rstrip().endswith('\\') and index + 1 < len(lines):
            parts[-1] = parts[-1].rstrip()[:-1]
            index += 1
            following = lines[index]
            if following.strip().startswith('#'):
                parts.append('\\')  # comment inside a continued instruction
                continue
            parts.append(following)
        joined = ' '.join(part for part in parts if part != '\\')
        index += 1
        # Heredocs: their bodies follow the instruction and are not instructions.
        for delimiter in re.findall(r'<<-?["\']?([A-Za-z_][A-Za-z0-9_]*)["\']?', joined):
            body = []
            while index < len(lines) and lines[index].strip() != delimiter:
                body.append(lines[index])
                index += 1
            index += 1
            joined += '\n' + '\n'.join(body)
        keyword = joined.split(None, 1)[0].upper()
        result.append((start, keyword, joined.split(None, 1)[1] if len(joined.split(None, 1)) > 1 else ''))
    return result


def split_flags(text):
    """--flag=value words before the arguments of COPY/ADD/RUN."""
    try:
        words = shlex.split(text, posix=True, comments=False) if not text.lstrip().startswith('[') else None
    except ValueError:
        words = text.split()
    if words is None:  # JSON form
        try:
            return {}, json.loads(text)
        except ValueError:
            raise Unsupported(f'cannot read instruction {text!r}')
    flags = {}
    while words and words[0].startswith('--'):
        name, _equals, value = words.pop(0)[2:].partition('=')
        flags.setdefault(name, []).append(value)
    if words and words[0].startswith('['):
        try:
            words = json.loads(' '.join(words))
        except ValueError:
            pass
    return flags, words


class Stage:
    def __init__(self, base, name, platform):
        self.base, self.name, self.platform = base, name, platform
        self.body, self.tail, self.marker = [], [], False


def stages_of(text):
    stages = []
    for _line, keyword, rest in instructions(text):
        if keyword == 'FROM':
            words = rest.split()
            platform = [word for word in words if word.startswith('--platform')]
            words = [word for word in words if not word.startswith('--')]
            name = words[2].lower() if len(words) >= 3 and words[1].upper() == 'AS' else None
            stages.append(Stage(words[0] if words else '', name, platform))
        elif not stages:
            continue  # global ARG lines
        elif keyword == 'MARKER':
            stages[-1].marker = True
        elif stages[-1].marker:
            stages[-1].tail.append((keyword, rest))
        else:
            stages[-1].body.append((keyword, rest))
    if not stages:
        raise Unsupported('Dockerfile has no FROM')
    return stages


def needed_stages(stages, target):
    names = {stage.name: number for number, stage in enumerate(stages) if stage.name}
    if target:
        if target.lower() not in names:
            raise Unsupported(f'unknown target {target}')
        start = names[target.lower()]
    else:
        start = len(stages) - 1
    needed, pending = set(), [start]

    def reference(value):
        value = value.lower()
        if value in names:
            return names[value]
        if value.isdigit() and int(value) < len(stages):
            return int(value)
        return None

    while pending:
        number = pending.pop()
        if number in needed:
            continue
        needed.add(number)
        stage = stages[number]
        found = reference(stage.base)
        if found is not None:
            pending.append(found)
        for keyword, rest in stage.body + stage.tail:
            if keyword in ('COPY', 'ADD', 'RUN'):
                flags, _words = split_flags(rest)
                sources = flags.get('from', []) + [
                    part.split('=', 1)[1] for mount in flags.get('mount', []) for part in mount.split(',')
                    if part.startswith('from=')]
                for source in sources:
                    found = reference(source)
                    if found is not None:
                        pending.append(found)
    return start, sorted(needed)


def sources_of(entries, stage_names, contexts):
    """Context paths and named contexts that instructions read."""
    paths, named = [], set()
    for keyword, rest in entries:
        if keyword in ('COPY', 'ADD'):
            flags, words = split_flags(rest)
            origin = (flags.get('from') or [None])[-1]
            sources = [word for word in words[:-1] if not word.startswith('<<')]
            if keyword == 'ADD':
                sources = [word for word in sources if not re.match(r'^[a-z][a-z0-9+.-]*://|^git@', word)]
            if origin is None:
                paths.extend(sources)
            elif origin.lower() in stage_names or origin.isdigit():
                continue
            elif origin in contexts:
                named.add(origin)
            # else an image reference: named in the Dockerfile text itself
        elif keyword == 'RUN':
            flags, _words = split_flags(rest)
            for mount in flags.get('mount', []):
                settings = dict(part.split('=', 1) if '=' in part else (part, '') for part in mount.split(','))
                if settings.get('type', 'bind') != 'bind':
                    if 'from' in settings and settings['from'] in contexts:
                        named.add(settings['from'])
                    continue
                origin = settings.get('from')
                if origin is None:
                    paths.append(settings.get('source', settings.get('src', '.')))
                elif origin in contexts:
                    named.add(origin)
    return paths, named


def glob_regex(pattern):
    """Go filepath.Match (COPY sources) as a regular expression."""
    result, index = '', 0
    while index < len(pattern):
        char = pattern[index]
        if char == '*':
            result += '[^/]*'
        elif char == '?':
            result += '[^/]'
        elif char == '[':
            end = pattern.find(']', index + 1)
            if end < 0:
                result += re.escape(char)
            else:
                body = pattern[index + 1:end]
                if body.startswith('^'):
                    body = '!' + body[1:]
                result += '[' + ('^' + body[1:] if body.startswith('!') else body).replace('\\', '\\\\') + ']'
                index = end
        elif char == '\\' and index + 1 < len(pattern):
            index += 1
            result += re.escape(pattern[index])
        else:
            result += re.escape(char)
        index += 1
    return re.compile(result + r'\Z')


def ignore_regex(pattern):
    """moby/patternmatcher: a .dockerignore pattern as a regular expression."""
    result, index = '^', 0
    while index < len(pattern):
        char = pattern[index]
        if char == '*':
            if index + 1 < len(pattern) and pattern[index + 1] == '*':
                index += 1
                if index + 1 < len(pattern) and pattern[index + 1] == '/':
                    index += 1
                if index + 1 >= len(pattern):
                    result += '.*'
                else:
                    result += '(.*/)?'
            else:
                result += '[^/]*'
        elif char == '?':
            result += '[^/]'
        elif char == '\\' and index + 1 < len(pattern):
            index += 1
            result += re.escape(pattern[index])
        elif char == '[':
            end = pattern.find(']', index + 1)
            if end < 0:
                result += re.escape(char)
            else:
                body = pattern[index + 1:end]
                result += '[' + ('^' + body[1:] if body.startswith(('!', '^')) else body) + ']'
                index = end
        else:
            result += re.escape(char)
        index += 1
    return re.compile(result + '$')


class Ignore:
    def __init__(self, text):
        self.patterns = []
        for line in (text or '').splitlines():
            line = line.strip()
            if not line or line.startswith('#'):
                continue
            exclusion = line.startswith('!')
            if exclusion:
                line = line[1:].strip()
            line = os.path.normpath(line).replace(os.sep, '/')
            if len(line) > 1 and line.startswith('/'):
                line = line[1:]
            if line == '.':
                continue
            self.patterns.append((exclusion, line, ignore_regex(line)))

    def excluded(self, path):
        parts = path.split('/')
        matched = False
        for exclusion, _text, regex in self.patterns:
            if exclusion != matched:
                continue
            hit = bool(regex.match(path)) or any(regex.match('/'.join(parts[:depth])) for depth in range(1, len(parts)))
            if hit:
                matched = not exclusion
        return matched

    def may_hold_exceptions(self, directory):
        # Descend into an excluded directory when an exception could match below it.
        prefix = directory + '/'
        for exclusion, text, _regex in self.patterns:
            if not exclusion:
                continue
            literal = re.split(r'[*?\[\\]', text, maxsplit=1)[0]
            if (literal + '/').startswith(prefix) or prefix.startswith(literal) or literal == '':
                return True
        return False


def context_files(root, ignore):
    """Relative paths (files, links, directories) Docker sends from the context."""
    found = []
    for folder, dirs, files in os.walk(root, followlinks=False):
        relative_folder = os.path.relpath(folder, root)
        relative_folder = '' if relative_folder == '.' else relative_folder + '/'
        kept = []
        for name in sorted(dirs):
            path = relative_folder + name
            if os.path.islink(os.path.join(folder, name)):
                files.append(name)
            elif not ignore.excluded(path):
                found.append(path)
                kept.append(name)
            elif ignore.may_hold_exceptions(path):
                kept.append(name)
        dirs[:] = kept
        for name in sorted(files):
            path = relative_folder + name
            if not ignore.excluded(path):
                found.append(path)
    return found


def select(found, patterns):
    """The context entries COPY sources take (a directory brings its contents)."""
    expressions, everything = [], False
    for pattern in patterns:
        if '$' in pattern:
            everything = True  # a variable: cannot tell, take the whole context
            continue
        clean = os.path.normpath(pattern.lstrip('/')).replace(os.sep, '/')
        if clean in ('.', ''):
            everything = True
            continue
        expressions.append(glob_regex(clean))
    if everything:
        return set(found)
    selected = set()
    for path in found:
        parts = path.split('/')
        for regex in expressions:
            if any(regex.match('/'.join(parts[:depth])) for depth in range(1, len(parts) + 1)):
                selected.add(path)
                break
    return selected


def entry_digest(root, path, masked):
    full = os.path.join(root, path)
    info = os.lstat(full)
    kind = 'l' if stat.S_ISLNK(info.st_mode) else 'd' if stat.S_ISDIR(info.st_mode) else 'f' if stat.S_ISREG(info.st_mode) else 'o'
    line = f'{kind} {stat.S_IMODE(info.st_mode):o} {path}'
    if kind == 'l':
        line += ' -> ' + os.readlink(full)
    elif kind == 'f':
        digest = hashlib.sha256()
        with open(full, 'rb') as stream:
            if masked:
                digest.update(VERSION.sub(b'<version>', stream.read()))
                line += ' masked'
            else:
                for block in iter(lambda: stream.read(1 << 20), b''):
                    digest.update(block)
        line += ' ' + digest.hexdigest()
    return line + '\n'


def tree_digest(root):
    digest = hashlib.sha256()
    for path in sorted(context_files(root, Ignore(''))):
        digest.update(entry_digest(root, path, False).encode())
    return digest.hexdigest()


def dockerfile_path(options, context):
    name = (values(options, '-f', '--file') or [None])[-1]
    if name in (None, ''):
        return os.path.join(context, 'Dockerfile')
    if name == '-':
        raise Unsupported('Dockerfile from standard input')
    return name if os.path.isabs(name) else os.path.join(os.getcwd(), name)


def ignore_file(dockerfile, context):
    specific = dockerfile + '.dockerignore'
    if os.path.isfile(specific):
        return specific
    general = os.path.join(context, '.dockerignore')
    return general if os.path.isfile(general) else None


def analyse(arguments):
    options, context = parse(arguments)
    names = {name for name, _value in options}
    if context == '-' or re.match(r'^[a-z][a-z0-9+.-]*://|^git@', context) or not os.path.isdir(context):
        raise Unsupported(f'context {context} is not a local directory')
    if names & NO_REUSE:
        raise Unsupported('options ' + ', '.join(sorted(names & NO_REUSE)) + ' are not reusable')
    dockerfile = dockerfile_path(options, context)
    with open(dockerfile, encoding='utf-8') as stream:
        text = stream.read()
    stages = stages_of(text)
    target = (values(options, '--target') or [None])[-1]
    start, needed = needed_stages(stages, target)
    stage_names = {stage.name for stage in stages if stage.name}
    contexts = {}
    for item in values(options, '--build-context'):
        name, _equals, value = item.partition('=')
        contexts[name] = value
    body_entries, tail_entries = [], stages[start].tail
    for number in needed:
        body_entries += stages[number].body
        if number != start:
            body_entries += stages[number].tail
    body_paths, body_named = sources_of(body_entries, stage_names, contexts)
    tail_paths, tail_named = sources_of(tail_entries, stage_names, contexts)
    # Stage bases that are named contexts.
    for number in needed:
        if stages[number].base in contexts:
            body_named.add(stages[number].base)
    ignore_name = ignore_file(dockerfile, context)
    ignore_text = open(ignore_name, encoding='utf-8').read() if ignore_name else ''
    found = context_files(context, Ignore(ignore_text))
    body_files = select(found, body_paths)
    tail_files = select(found, tail_paths)
    tail_text = '\n'.join(f'{keyword} {rest}' for keyword, rest in tail_entries)
    body_text = '\n'.join(line for line in text.splitlines())
    if stages[start].marker:
        # The Dockerfile without the target's version layer (its instructions are
        # fingerprinted as text, below).
        lines, keep, current, marker_seen = text.splitlines(), [], -1, False
        for line in lines:
            if re.match(r'^\s*FROM\s', line, re.IGNORECASE):
                current += 1
                marker_seen = False
            if current == start and MARKER.match(line):
                marker_seen = True
            if not (current == start and marker_seen):
                keep.append(line)
        body_text = '\n'.join(keep)
    used = build_args(options)
    referenced = {name for name in used if re.search(r'\$\{?' + re.escape(name) + r'\b', body_text)
                  or re.search(r'^\s*ARG\s+' + re.escape(name) + r'\b', body_text, re.MULTILINE | re.IGNORECASE)}
    digest = hashlib.sha256()
    digest.update((FORMAT + '\n').encode())
    digest.update(b'dockerfile\0' + body_text.encode() + b'\0version layer\0' + tail_text.encode() + b'\0')
    digest.update(b'dockerignore\0' + ignore_text.encode() + b'\0')
    digest.update(f'target {target or ""}\n'.encode())
    for name, value in sorted(options, key=lambda item: (item[0], item[1] or '')):
        if name in NEUTRAL or name in REBUILD or name in ('-f', '--file', '-t', '--tag', '--label', '--build-arg',
                                                           '--build-context', '--target'):
            continue
        digest.update(f'option {name} {value}\n'.encode())
    for name in sorted(referenced):
        digest.update(f'arg {name}={used[name]}\n'.encode())
    for name in sorted(body_named):
        digest.update(f'context {name} {tree_digest(contexts[name])}\n'.encode())
    for path in sorted(body_files):
        digest.update(entry_digest(context, path, path in tail_files).encode())
    return {
        'fingerprint': digest.hexdigest(), 'options': options, 'context': context, 'dockerfile': dockerfile,
        'ignore': ignore_name, 'tail': tail_entries, 'tail_named': sorted(tail_named),
        'files': len(body_files), 'rebuild': bool(names & REBUILD),
    }


def repository(options):
    tags = values(options, '-t', '--tag')
    if not tags:
        return None
    reference = tags[0]
    if '@' in reference:
        reference = reference.split('@', 1)[0]
    if ':' in reference.rsplit('/', 1)[-1]:
        reference = reference.rsplit(':', 1)[0]
    return reference


def inspect(reference):
    process = subprocess.run(docker() + ['image', 'inspect', reference], capture_output=True, text=True)
    if process.returncode:
        return None
    try:
        return json.loads(process.stdout)[0]
    except (ValueError, IndexError, KeyError):
        return None


def age_days(image):
    created = (image.get('Created') or '').strip()
    match = re.match(r'(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)', created)
    if not match:
        return 0
    moment = datetime.datetime.strptime(match.group(1), '%Y-%m-%dT%H:%M:%S').replace(tzinfo=datetime.timezone.utc)
    return int((datetime.datetime.now(datetime.timezone.utc) - moment).total_seconds() // 86400)


def reusable(options, fingerprint):
    repo = repository(options)
    if not repo:
        return None
    reference = f'{repo}:fp-{fingerprint[:24]}'
    image = inspect(reference)
    if not image or ((image.get('Config') or {}).get('Labels') or {}).get(LABEL) != fingerprint:
        return None
    limit = os.environ.get('VANTAGE_IMAGE_MAX_AGE_DAYS', '0')
    limit = int(limit) if limit.isdigit() else 0
    if limit and age_days(image) >= limit:
        say(f'{reference} is {age_days(image)} day(s) old (limit {limit}): rebuilding for upstream updates')
        return None
    return reference


def thin_build(analysis, reference):
    """FROM the reusable image: current labels and tags, and the version layer."""
    options, context = analysis['options'], analysis['context']
    folder = tempfile.mkdtemp(prefix='vantage-image.')
    try:
        dockerfile = os.path.join(folder, 'Dockerfile')
        with open(dockerfile, 'w', encoding='utf-8') as stream:
            stream.write(f'FROM {reference}\n')
            for keyword, rest in analysis['tail']:
                stream.write(f'{keyword} {rest}\n')
        if analysis['ignore'] and analysis['ignore'].endswith('.dockerignore') and \
                os.path.basename(analysis['ignore']) != '.dockerignore':
            shutil.copyfile(analysis['ignore'], dockerfile + '.dockerignore')
        kept = []
        for name, value in options:
            if name in ('-f', '--file', '--target') or name in REBUILD:
                continue
            kept += [name] if value is None else [name, value]
        command = docker() + ['build'] + kept + ['--file', dockerfile, context]
        return subprocess.call(command)
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def full_build(arguments, analysis, fingerprint):
    extra = []
    repo = repository(analysis['options']) if analysis else None
    if fingerprint and repo:
        extra = ['--label', f'{LABEL}={fingerprint}', '--tag', f'{repo}:fp-{fingerprint[:24]}']
    options, context = parse(arguments)
    rest = []
    for name, value in options:
        rest += [name] if value is None else [name, value]
    return subprocess.call(docker() + ['build'] + rest + extra + [context])


def main(argv):
    if not argv:
        raise SystemExit('usage: vantage-image.sh build|reuse|fingerprint [--fingerprint FP] DOCKER-BUILD-ARGS...')
    command, arguments = argv[0], argv[1:]
    given = None
    if arguments[:1] == ['--fingerprint'] and len(arguments) >= 2:
        given, arguments = arguments[1], arguments[2:]
    elif arguments and arguments[0].startswith('--fingerprint='):
        given, arguments = arguments[0].split('=', 1)[1], arguments[1:]
    if given is not None and not re.fullmatch(r'[0-9a-f]{64}', given):
        raise SystemExit('[vantage-image] --fingerprint needs 64 hexadecimal digits')
    try:
        analysis = analyse(arguments)
    except Unsupported as error:
        if command != 'build':
            raise SystemExit(f'[vantage-image] {error}')
        say(f'building without reuse: {error}')
        return full_build(arguments, None, None)
    except (OSError, UnicodeDecodeError) as error:
        raise SystemExit(f'[vantage-image] {error}')
    fingerprint = given or analysis['fingerprint']
    if command == 'fingerprint':
        print(fingerprint)
        return 0
    if command not in ('build', 'reuse'):
        raise SystemExit(f'[vantage-image] unknown command {command}')
    tags = ' '.join(values(analysis['options'], '-t', '--tag'))
    forced = analysis['rebuild'] or os.environ.get('VANTAGE_IMAGE_REBUILD') == '1'
    reference = None if forced else reusable(analysis['options'], fingerprint)
    if reference:
        say(f'{tags}: content unchanged, reusing {reference} (fingerprint {fingerprint[:24]}); '
            f'applying labels{" and the version layer" if analysis["tail"] else ""}')
        return thin_build(analysis, reference)
    if command == 'reuse':
        return 3
    say(f'{tags}: building ({"forced rebuild" if forced else "no image with this content"}; '
        f'fingerprint {fingerprint[:24]}, {analysis["files"]} context file(s))')
    return full_build(arguments, analysis, fingerprint)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
PYTHON
}

vantage_image_build() { vantage_image__python build "$@"; }
vantage_image_reuse() { vantage_image__python reuse "$@"; }
vantage_image_fingerprint() { vantage_image__python fingerprint "$@"; }

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -Eeuo pipefail
    case "${1:-}" in
        build|reuse|fingerprint) vantage_image__python "$@" ;;
        tree-fingerprint) shift; vantage_image_tree_fingerprint "$@" ;;
        *) sed -n '4,55p' "$0" >&2; exit 2 ;;
    esac
fi
# Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
