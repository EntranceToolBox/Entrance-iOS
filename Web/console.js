const surface = document.getElementById('surface');
const colorScheme = matchMedia('(prefers-color-scheme: dark)');
let terminal;
let sshSocket;
let desktop;
let opening = false;
let control = false;

function sendStatus(status, message = '', code = '', fingerprint = '') {
    window.webkit.messageHandlers.entranceEvents.postMessage({ status, message, code, fingerprint });
}

function socketURL(path, token, params = {}) {
    const url = new URL(path, location.href);
    url.protocol = 'ws:';
    url.search = new URLSearchParams({ token, ...params });
    return url.toString();
}

function terminalTheme() {
    if (colorScheme.matches) {
        return {
            background: '#101113', foreground: '#f2f3f5', cursor: '#8ab8fc',
            selectionBackground: '#304770', black: '#18191d', red: '#ff777c',
            green: '#84d496', yellow: '#efc371', blue: '#8ab8fc',
        };
    }
    return {
        background: '#f6f7f8', foreground: '#202124', cursor: '#2454a4',
        selectionBackground: '#c3d8ff', black: '#202124', red: '#a32032',
        green: '#176c3b', yellow: '#805000', blue: '#2454a4',
    };
}

function sendSSH(message) {
    if (sshSocket?.readyState === WebSocket.OPEN) {
        sshSocket.send(JSON.stringify(message));
    }
}

function writeInput(data) {
    if (control && data.length === 1) {
        const character = data.toUpperCase().charCodeAt(0);
        if (character >= 64 && character <= 95) data = String.fromCharCode(character - 64);
        control = false;
        sendStatus('controlOff');
    }
    sendSSH({ type: 'data', data });
}

function startSSH(token, connection) {
    surface.className = 'terminal';
    terminal = new window.Terminal({
        fontSize: 14,
        fontFamily: 'Menlo, monospace',
        cursorBlink: true,
        scrollback: 3000,
        theme: terminalTheme(),
    });
    const fit = new window.FitAddon.FitAddon();
    terminal.loadAddon(fit);
    terminal.open(surface);
    fit.fit();
    colorScheme.addEventListener('change', () => { terminal.options.theme = terminalTheme(); });
    new ResizeObserver(() => fit.fit()).observe(surface);
    terminal.onResize(({ cols, rows }) => sendSSH({ type: 'resize', rows, cols }));
    terminal.onData(writeInput);
    surface.addEventListener('pointerup', () => terminal.focus());

    const socket = new WebSocket(socketURL('/ssh', token));
    sshSocket = socket;
    let finished = false;

    socket.addEventListener('open', () => {
        sendSSH({ ...connection, type: 'connect', cols: terminal.cols, rows: terminal.rows });
    });
    socket.addEventListener('message', (event) => {
        const body = JSON.parse(event.data);
        if (body.type === 'data') {
            terminal.write(body.data);
        } else if (body.type === 'connected') {
            sendStatus('connected');
        } else if (body.type === 'error') {
            finished = true;
            sendStatus('error', body.message, body.code, body.fingerprint);
            socket.close();
        } else if (body.type === 'disconnected') {
            finished = true;
            sendStatus('disconnected');
            socket.close();
        }
    });
    socket.addEventListener('error', () => {
        if (!finished) sendStatus('error', 'The local connection service is unavailable.');
        finished = true;
    });
    socket.addEventListener('close', () => {
        if (!finished) sendStatus('disconnected');
    });
}

async function startVNC(token, connection) {
    const { default: RFB } = await import('/assets/vendor/novnc/core/rfb.js');
    surface.className = 'desktop';
    const url = socketURL('/vnc', token, { host: connection.host, port: String(connection.port) });
    desktop = new RFB(surface, url, {
        credentials: { password: connection.password },
        wsProtocols: ['binary'],
    });
    desktop.scaleViewport = true;

    let error = false;
    desktop.addEventListener('connect', () => sendStatus('connected'));
    desktop.addEventListener('disconnect', () => {
        if (!error) sendStatus('disconnected');
    });
    desktop.addEventListener('credentialsrequired', () => {
        error = true;
        sendStatus('error', 'The VNC server requires credentials. Check the password and try again.');
        desktop.disconnect();
    });
    desktop.addEventListener('securityfailure', ({ detail }) => {
        error = true;
        sendStatus('error', detail?.reason || 'The VNC server rejected authentication.');
    });
}

window.entranceConnect = async (token, connection) => {
    if (opening) return;
    opening = true;
    try {
        if (connection.tool === 'ssh') startSSH(token, connection);
        if (connection.tool === 'vnc') await startVNC(token, connection);
    } catch {
        sendStatus('error', 'Could not start the remote session.');
    }
};

window.entranceCommand = (command, text) => {
    switch (command) {
    case 'ctrl-on':
        control = true;
        break;
    case 'ctrl-off':
        control = false;
        break;
    case 'esc':
        writeInput('\u001b');
        break;
    case 'tab':
        writeInput('\t');
        break;
    case 'ctrl-c':
        writeInput('\u0003');
        break;
    case 'desktop-text':
        for (const character of text) {
            const point = character.codePointAt(0);
            if (point < 32 || point === 127) continue;
            desktop?.sendKey(point <= 255 ? point : 0x01000000 + point, '');
        }
        break;
    case 'ctrl-alt-del':
        desktop?.sendCtrlAltDel();
        break;
    }
};
