// Stage the reviewed protocol code and its dependencies from an immutable Entrance revision.
'use strict';

const { execFile, execFileSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const run = require('node:util').promisify(execFile);

const revision = 'e388288d129861e8b3abef4a83612cb7d716753d';
const [repoArg, outputArg, webArg] = process.argv.slice(2);
if (!repoArg || !outputArg) {
    throw new Error('Usage: node scripts/stage-entrance.js ENTRANCE_REPO OUTPUT_DIR [WEB_DIRECTORY]');
}
const repo = fs.realpathSync(repoArg);
const output = path.resolve(outputArg);
const web = webArg && fs.realpathSync(webArg);
const backend = path.join(__dirname, '..', 'mobile-node');
const repository = 'https://github.com/fcanlnony/Entrance';

async function git(args) {
    const { stdout } = await run('git', ['-C', repo, ...args], { encoding: 'buffer', maxBuffer: 16 * 1024 * 1024 });
    return stdout;
}

function read(file) {
    return git(['show', `${revision}:${file}`]);
}

function excerpt(source, first, after) {
    const start = source.indexOf(first);
    const end = source.indexOf(after, start + first.length);
    if (start < 0 || end < 0) throw new Error(`Upstream selection changed: ${first}`);
    return source.slice(start, end).trimEnd();
}

function replaceOnce(source, before, after) {
    const index = source.indexOf(before);
    if (index < 0 || source.indexOf(before, index + before.length) >= 0) {
        throw new Error(`Upstream patch context changed: ${before}`);
    }
    return source.slice(0, index) + after + source.slice(index + before.length);
}

function checkedOutput() {
    const parsed = path.parse(output);
    let existing = output;
    while (!fs.existsSync(existing)) existing = path.dirname(existing);
    const resolved = path.join(fs.realpathSync(existing), path.relative(existing, output));
    const inside = (parent, child) => child === parent || child.startsWith(parent + path.sep);
    if (output === parsed.root || inside(repo, resolved) || inside(resolved, repo) ||
        inside(resolved, backend) || (web && inside(resolved, web))) {
        throw new Error('Use a separate output directory outside the upstream checkout');
    }
    if (!fs.existsSync(output) || fs.readdirSync(output).length === 0) return;
    const manifest = path.join(output, 'entrance-upstream.json');
    if (!fs.existsSync(manifest) || JSON.parse(fs.readFileSync(manifest, 'utf8')).repository !== repository) {
        throw new Error('Use an empty output directory or an existing Entrance staging directory');
    }
}

async function stageInto(directory) {
    function write(file, bytes) {
        const dest = path.join(directory, file);
        fs.mkdirSync(path.dirname(dest), { recursive: true });
        fs.writeFileSync(dest, bytes);
    }

    const server = (await read('server.js')).toString('utf8');
    const credentialHelpers = excerpt(server, 'function normalizeStringValue(', 'async function hashPassword(');
    const shellOptions = excerpt(server, 'sshClient.shell({', '}, (err, shellStream)');
    const openShell = shellOptions.replace('cols: 80', 'cols').replace('rows: 24', 'rows');
    const sftpHandlers = excerpt(server, "app.get('/api/sftp/home/", "app.delete('/api/sftp/delete/");
    write('upstream/ssh.js', [
        "'use strict';",
        'const SSH_MAX = { host: 255, username: 128 };',
        'const SSH_PASSWORD_MAX_LENGTH = 2048;',
        'const SSH_PASSPHRASE_MAX_LENGTH = 4096;',
        'const SSH_PRIVATE_KEY_MAX_LENGTH = 65536;',
        "const SSH_AUTH_TYPE_PASSWORD = 'password';",
        "const SSH_AUTH_TYPE_KEY = 'key';",
        credentialHelpers,
        'function openShell(sshClient, cols, rows, callback) {',
        '    ' + openShell.replace(/\n\s+/g, '\n        '),
        '    }, callback);',
        '}',
        'module.exports = { SSH_MAX, normalizeRequiredString, normalizePort, resolveSshCredentials, applyCredentialsToSshConfig, openShell };',
        '',
    ].join('\n'));
    write('upstream/sftp.js', [
        "'use strict';",
        'module.exports = function registerUpstreamSftp(app, getSftpSessionForRequest) {',
        sftpHandlers.replace(/^/gm, '    '),
        '};',
        '',
    ].join('\n'));

    let vnc = (await read('vnc.js')).toString('utf8');
    // Register the TCP connection before it opens so a closed WebSocket cancels pending dials.
    vnc = replaceOnce(vnc, "tcpSocket = net.createConnection({ host: normalizedHost, port }, () => {\n                    console.log(`[VNC] TCP 连接成功: ${normalizedHost}:${port}`);\n\n                    this.sessions.set(sessionId, {", "tcpSocket = net.createConnection({ host: normalizedHost, port });\n                this.sessions.set(sessionId, {");
    vnc = replaceOnce(vnc, 'createdAt: new Date()\n                    });\n                });', 'createdAt: new Date()\n                });');
    // WebSocket close reasons are limited to 123 bytes. Network errors can contain long hostnames.
    vnc = vnc.replaceAll("ws.close(1011, err.message);", "ws.close(1011, 'VNC connection failed');");
    write('upstream/vnc.js', vnc);

    const vendorRoot = 'public/assets/vendor/';
    const files = (await git(['ls-tree', '-r', '--name-only', '-z', revision, '--',
        vendorRoot + 'xterm', vendorRoot + 'xterm-addon-fit', vendorRoot + 'novnc'])).toString().split('\0').filter(Boolean);
    for (const file of files) write(file.replace(/^public\//, ''), await read(file));
    write('ENTRANCE-LICENSE', await read('LICENSE'));
    for (const file of ['server.js', 'package.json', 'package-lock.json']) {
        write(file, fs.readFileSync(path.join(backend, file)));
    }
    if (web) {
        for (const file of fs.readdirSync(web)) {
            if (!/^[\w.-]+\.(?:html|css|js)$/.test(file) || !fs.lstatSync(path.join(web, file)).isFile()) {
                throw new Error(`Unexpected WebView asset: ${file}`);
            }
            write(path.join('web', file), fs.readFileSync(path.join(web, file)));
        }
    }

    const staged = { repository, ref: 'main', revision,
        files: ['server.js (SSH shell/credentials and SFTP home/list/mkdir excerpts)', 'vnc.js', ...files, 'LICENSE'] };
    write('entrance-upstream.json', JSON.stringify(staged, null, 2) + '\n');
    execFileSync('npm', ['ci', '--omit=optional', '--ignore-scripts', '--no-bin-links', '--no-audit', '--no-fund'], {
        cwd: directory, stdio: 'inherit',
    });
    execFileSync('patch', ['-p1', '-F', '0', '-i', path.join(__dirname, 'patches', 'ssh2-jitless.patch')], {
        cwd: path.join(directory, 'node_modules', 'ssh2'), stdio: 'inherit',
    });
}

async function stage() {
    checkedOutput();
    await git(['cat-file', '-e', `${revision}^{commit}`]);
    fs.mkdirSync(path.dirname(output), { recursive: true });
    const directory = fs.mkdtempSync(output + '-');
    try {
        await stageInto(directory);
        checkedOutput();
        fs.rmSync(output, { force: true, recursive: true });
        fs.renameSync(directory, output);
    } finally {
        fs.rmSync(directory, { force: true, recursive: true });
    }
}

stage().catch((error) => {
    console.error(error.message);
    process.exitCode = 1;
});
