'use strict';

const crypto = require('node:crypto');
const { EventEmitter, once } = require('node:events');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { pipeline } = require('node:stream/promises');
const { StringDecoder } = require('node:string_decoder');
const express = require('express');
const { Client } = require('ssh2');
const WebSocket = require('ws');
const ssh = require('./upstream/ssh');
const registerUpstreamSftp = require('./upstream/sftp');
const vnc = require('./upstream/vnc');

const [readyFile, controlFile] = process.argv.slice(2);
if (!readyFile || !controlFile) throw new Error('Pass the private ready and control file paths');
const knownHostsFile = path.join(path.dirname(readyFile), 'known-hosts.json');
let knownHosts;
try {
    knownHosts = JSON.parse(fs.readFileSync(knownHostsFile, 'utf8'));
    if (!knownHosts || typeof knownHosts !== 'object' || Array.isArray(knownHosts)) throw new Error('Invalid known hosts');
} catch (error) {
    if (error.code !== 'ENOENT') throw error;
    knownHosts = {};
}

function atomicWrite(file, value) {
    const temp = file + '.tmp';
    fs.writeFileSync(temp, JSON.stringify(value), { mode: 0o600 });
    fs.renameSync(temp, file);
}

class RequestError extends Error {
    constructor(status, message, code, fingerprint) {
        super(message);
        this.status = status;
        this.code = code;
        this.fingerprint = fingerprint;
    }
}

function details(error) {
    return { code: error.code, fingerprint: error.fingerprint };
}

function sshConfig(input, state) {
    const host = ssh.normalizeRequiredString(input.host, '主机地址', ssh.SSH_MAX.host);
    const username = ssh.normalizeRequiredString(input.username, '用户名', ssh.SSH_MAX.username);
    const port = ssh.normalizePort(input.port);
    const credentials = ssh.resolveSshCredentials(input);
    const knownHostId = JSON.stringify([host.toLowerCase(), port]);
    const config = {
        host, port, username, readyTimeout: 30000, keepaliveInterval: 10000, hostHash: 'sha256',
        hostVerifier(hash) {
            const fingerprint = 'SHA256:' + Buffer.from(hash, 'hex').toString('base64').replace(/=+$/, '');
            const known = knownHosts[knownHostId];
            if (known) {
                if (known === fingerprint) return true;
                state.error = new RequestError(409, 'SSH host key changed', 'HOST_KEY_CHANGED', fingerprint);
                return false;
            }
            if (input.hostFingerprint !== fingerprint) {
                state.error = new RequestError(409, 'Verify the SSH host key fingerprint', 'HOST_KEY_UNTRUSTED', fingerprint);
                return false;
            }
            try {
                const updated = { ...knownHosts, [knownHostId]: fingerprint };
                atomicWrite(knownHostsFile, updated);
                knownHosts = updated;
                return true;
            } catch {
                state.error = new RequestError(500, 'Unable to save SSH host key');
                return false;
            }
        },
    };
    ssh.applyCredentialsToSshConfig(config, credentials);
    return config;
}

function connectSsh(input, connect, clients) {
    const client = new Client();
    const state = {};
    let config;
    try {
        config = sshConfig(input, state);
    } catch (error) {
        return Promise.reject(new RequestError(400, error.message));
    }
    clients.add(client);
    return new Promise((resolve, reject) => {
        const fail = (error) => {
            clients.delete(client);
            client.destroy();
            reject(state.error || new RequestError(502, error?.message || 'SSH connection closed'));
        };
        client.on('error', fail);
        client.once('close', () => fail());
        client.once('ready', () => {
            connect(client, (error, channel) => {
                if (error) fail(error);
                else if (clients.has(client)) resolve({ client, channel });
            });
        });
        try {
            client.connect(config);
        } catch (error) {
            fail(error);
        }
    });
}

function terminal(ws) {
    const clients = new Set();
    let channel;
    let opening = false;
    function send(message) {
        if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(message));
    }
    function disconnect() {
        channel = undefined;
        for (const client of clients) client.destroy();
        clients.clear();
    }
    ws.on('error', disconnect);
    ws.on('close', disconnect);
    ws.on('message', async (raw) => {
        try {
            const input = JSON.parse(raw.toString());
            switch (input.type) {
            case 'connect': {
                if (opening || channel) return;
                opening = true;
                try {
                    const result = await connectSsh(input, (client, callback) => {
                        const cols = Number.isInteger(input.cols) ? Math.min(500, Math.max(1, input.cols)) : 80;
                        const rows = Number.isInteger(input.rows) ? Math.min(500, Math.max(1, input.rows)) : 24;
                        ssh.openShell(client, cols, rows, callback);
                    }, clients);
                    channel = result.channel;
                    for (const source of [channel, channel.stderr]) {
                        const decoder = new StringDecoder('utf8');
                        source.on('data', (bytes) => {
                            const value = decoder.write(bytes);
                            if (value) send({ type: 'data', data: value });
                        });
                        source.on('end', () => {
                            const value = decoder.end();
                            if (value) send({ type: 'data', data: value });
                        });
                    }
                    channel.once('close', () => {
                        if (channel !== result.channel) return;
                        disconnect();
                        send({ type: 'disconnected' });
                    });
                    channel.on('error', (error) => send({ type: 'error', message: error.message }));
                    send({ type: 'connected' });
                } finally {
                    opening = false;
                }
                break;
            }
            case 'data':
                if (channel?.writable && typeof input.data === 'string') channel.write(input.data);
                break;
            case 'resize':
                if (channel && [input.rows, input.cols].every((size) => Number.isInteger(size) && size > 0 && size <= 500)) {
                    channel.setWindow(input.rows, input.cols, 0, 0);
                }
                break;
            case 'disconnect':
                disconnect();
                send({ type: 'disconnected' });
                break;
            }
        } catch (error) {
            send({ type: 'error', message: error.message, ...details(error) });
        }
    });
}

function sftpRoutes(app, sessions, clients) {
    function getSession(id) {
        const session = sessions.get(id);
        return session ? { session } : { error: { status: 404, message: 'SFTP session does not exist' } };
    }
    function requiredSession(req) {
        const { session, error } = getSession(req.params.sessionId);
        if (error) throw new RequestError(error.status, error.message);
        return session;
    }
    function remotePath(req) {
        const value = req.query.path;
        if (typeof value !== 'string' || !value || value.includes('\0')) throw new RequestError(400, 'Remote path required');
        return value;
    }
    function route(handler) {
        return (req, res, next) => Promise.resolve().then(() => handler(req, res)).catch(next);
    }

    app.post('/api/sftp/connect', route(async (req, res) => {
        const pending = new Set();
        function cancel() {
            for (const client of pending) client.destroy();
        }
        res.once('close', cancel);
        try {
            const { client, channel } = await connectSsh(req.body || {}, (connection, callback) => {
                connection.sftp(callback);
            }, {
                add(client) { pending.add(client); clients.add(client); },
                delete(client) { pending.delete(client); clients.delete(client); },
                has(client) { return pending.has(client); },
            });
            if (res.destroyed) {
                client.destroy();
                return;
            }
            const sessionId = crypto.randomUUID();
            sessions.set(sessionId, { client, sftp: channel });
            client.once('close', () => sessions.delete(sessionId));
            channel.on('error', () => client.destroy());
            channel.once('close', () => client.destroy());
            pending.delete(client);
            res.json({ sessionId });
        } finally {
            res.off('close', cancel);
        }
    }));
    app.post('/api/sftp/disconnect/:sessionId', route((req, res) => {
        const { client } = requiredSession(req);
        sessions.delete(req.params.sessionId);
        client.end();
        res.json({ message: '断开成功' });
    }));
    registerUpstreamSftp(app, getSession);

    app.delete('/api/sftp/delete/:sessionId', route(async (req, res) => {
        const { sftp } = requiredSession(req);
        const dest = remotePath(req);
        await new Promise((resolve, reject) => {
            const operation = req.query.type === 'folder' ? 'rmdir' : 'unlink';
            sftp[operation](dest, (error) => error ? reject(error) : resolve());
        });
        res.json({ message: '删除成功' });
    }));
    app.put('/api/sftp/upload/:sessionId', route(async (req, res) => {
        const { sftp } = requiredSession(req);
        const dest = remotePath(req);
        const temporary = path.posix.join(path.posix.dirname(dest), '.entrance-upload-' + crypto.randomUUID());
        const output = sftp.createWriteStream(temporary, { autoClose: false, flags: 'wx', mode: 0o600 });
        const cancel = () => output.destroy(new Error('Upload interrupted'));
        let complete = false;
        // Keep the HTTP response available on remote write errors.
        res.once('close', cancel);
        try {
            if (res.destroyed) cancel();
            await once(output, 'open');
            await new Promise((resolve, reject) => {
                output.once('finish', () => output.destroy());
                output.once('error', reject);
                output.once('close', resolve);
                req.pipe(output);
            });
            if (res.destroyed) throw new Error('Upload interrupted');
            await new Promise((resolve, reject) => {
                const callback = (error) => error ? reject(error) : resolve();
                try {
                    sftp.ext_openssh_rename(temporary, dest, callback);
                } catch (error) {
                    if (error.message !== 'Server does not support this extended request') throw error;
                    sftp.rename(temporary, dest, callback);
                }
            });
            complete = true;
        } finally {
            req.unpipe(output);
            output.destroy();
            res.off('close', cancel);
            if (!complete) sftp.unlink(temporary, () => {});
        }
        res.json({ message: '上传成功' });
    }));
    app.get('/api/sftp/download/:sessionId', route(async (req, res) => {
        const { sftp } = requiredSession(req);
        const file = remotePath(req);
        const stats = await new Promise((resolve, reject) => {
            sftp.stat(file, (error, result) => error ? reject(error) : resolve(result));
        });
        if (!stats.isFile()) throw new RequestError(400, 'Remote path is not a regular file');
        const input = sftp.createReadStream(file);
        await new Promise((resolve, reject) => {
            input.once('open', resolve);
            input.once('error', reject);
        });
        res.attachment(path.posix.basename(file));
        res.type('application/octet-stream');
        await pipeline(input, res);
    }));
}

let current;
function start() {
    const token = crypto.randomBytes(32).toString('hex');
    const tokenBytes = Buffer.from(token);
    const clients = new Set();
    const sessions = new Map();
    const connections = new Set();
    const app = express();
    const server = http.createServer(app);
    const sshSockets = new WebSocket.Server({ noServer: true, maxPayload: 256 * 1024 });
    const vncUpgrades = new EventEmitter();
    let origin;
    function authorized(candidate) {
        return typeof candidate === 'string' && candidate.length === token.length &&
            Buffer.byteLength(candidate) === tokenBytes.length && crypto.timingSafeEqual(Buffer.from(candidate), tokenBytes);
    }
    app.disable('x-powered-by');
    app.use((req, res, next) => {
        if (!origin || req.headers.host !== new URL(origin).host || (req.headers.origin && req.headers.origin !== origin)) {
            return res.status(403).end();
        }
        const socketOrigin = origin.replace('http:', 'ws:');
        res.set({
            'Cache-Control': 'no-store',
            'Referrer-Policy': 'no-referrer',
            'X-Content-Type-Options': 'nosniff',
            'Content-Security-Policy': `default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self' ${socketOrigin}; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
        });
        next();
    });
    app.use('/api', (req, res, next) => {
        if (!authorized(req.headers.authorization?.replace(/^Bearer /, ''))) {
            return res.status(401).json({ error: 'Unauthorized' });
        }
        next();
    });
    const parseJson = express.json({ limit: '256kb' });
    app.use('/api', (req, res, next) => {
        if (req.method === 'POST') return parseJson(req, res, next);
        next();
    });
    sftpRoutes(app, sessions, clients);
    app.get('/health', (_req, res) => res.json({ status: 'ok' }));
    app.use('/assets', express.static(path.join(__dirname, 'assets'), { index: false }));
    app.use(express.static(path.join(__dirname, 'web')));
    app.use((error, _req, res, next) => {
        if (res.headersSent || res.destroyed) return next(error);
        const status = error.status >= 400 && error.status < 600 ? error.status : 502;
        res.status(status).json({ error: error.message || 'Request failed', ...details(error) });
    });
    vnc.init(vncUpgrades, '/vnc', { verifyToken: authorized });
    server.on('connection', (connection) => {
        connections.add(connection);
        connection.once('close', () => connections.delete(connection));
    });
    server.on('upgrade', (req, socket, head) => {
        if (!origin || req.headers.host !== new URL(origin).host || req.headers.origin !== origin) return socket.destroy();
        let url;
        try {
            url = new URL(req.url, origin);
        } catch {
            return socket.destroy();
        }
        if (!authorized(url.searchParams.get('token'))) return socket.destroy();
        if (url.pathname === '/ssh') {
            return sshSockets.handleUpgrade(req, socket, head, terminal);
        }
        const host = url.searchParams.get('host');
        const port = url.searchParams.get('port') ?? '5900';
        if (url.pathname === '/vnc' && host?.trim() && host.length <= 255 &&
            /^\d{1,5}$/.test(port) && Number(port) >= 1 && Number(port) <= 65535) {
            return vncUpgrades.emit('upgrade', req, socket, head);
        }
        socket.destroy();
    });
    const state = {
        close() {
            origin = undefined;
            fs.rmSync(readyFile, { force: true });
            vnc.closeAll();
            vnc.wss.close();
            for (const socket of sshSockets.clients) socket.terminate();
            sshSockets.close();
            for (const client of clients) client.destroy();
            for (const connection of connections) connection.destroy();
            server.close();
        },
    };
    server.once('error', (error) => {
        if (current === state) {
            current = undefined;
            state.close();
        }
        console.error('Entrance loopback server error:', error.code || 'unknown');
    });
    server.listen(0, '127.0.0.1', () => {
        if (current !== state) return;
        origin = `http://127.0.0.1:${server.address().port}`;
        atomicWrite(readyFile, { origin, token });
    });
    return state;
}

fs.rmSync(readyFile, { force: true });
function update() {
    let active;
    try {
        active = fs.readFileSync(controlFile, 'utf8').trim() === 'active';
    } catch (error) {
        if (error.code !== 'ENOENT') throw error;
    }
    if (active && !current) current = start();
    if (!active && current) {
        current.close();
        current = undefined;
    }
}
update();
setInterval(update, 200);
