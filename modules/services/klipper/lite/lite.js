// A small page for a quick look at the printer. It talks to Moonraker, not to Mainsail.
const $ = (id) => document.getElementById(id)
const el = (tag, props = {}, ...kids) => {
    const e = Object.assign(document.createElement(tag), props)
    e.append(...kids)
    return e
}
const COLORS = ['#f44336', '#2196f3', '#4caf50', '#ff9800', '#9c27b0', '#00bcd4', '#ffeb3b', '#e91e63', '#8bc34a', '#ff5722', '#3f51b5', '#009688']
const label = (o) => o.replace(/^\S+ /, '').replace(/_/g, ' ')

let ws, nextId, waits, printer, rows, history, stream

function call(method, params = {}) {
    return new Promise((resolve, reject) => {
        waits.set(++nextId, { resolve, reject })
        ws.send(JSON.stringify({ jsonrpc: '2.0', method, params, id: nextId }))
    })
}
const log = (text) => {
    $('log').textContent = ($('log').textContent + '\n' + text).trim().split('\n').slice(-30).join('\n')
    $('log').scrollTop = 1e6
}
const gcode = (script) => {
    log('> ' + script)
    return call('printer.gcode.script', { script }).catch((e) => log(e.message))
}

// Resolves to the values typed in, or null when closed.
function ask(title, ok, fields = []) {
    const inputs = fields.map(([name, value]) => el('input', { name, placeholder: value ?? '', autocomplete: 'off' }))
    $('askTitle').textContent = title
    $('askOk').textContent = ok
    $('askBody').replaceChildren(...inputs.map((i) => el('label', {}, i.name, i)))
    $('ask').returnValue = ''
    $('ask').showModal()
    return new Promise((done) => {
        $('ask').onclose = () => done($('ask').returnValue === 'ok' ? inputs.filter((i) => i.value.trim()).map((i) => [i.name, i.value.trim()]) : null)
    })
}

// Pause, resume and cancel have their own buttons.
function drawMacros(objects, config) {
    const macros = objects.filter((o) => /^gcode_macro (?!_|(PAUSE|RESUME|CANCEL_PRINT)$)/i.test(o)).sort((a, b) => a.localeCompare(b, undefined, { numeric: true }))
    $('macros').replaceChildren(...macros.map((o) => {
        const name = o.slice(12)
        const source = config[o.toLowerCase()]?.gcode ?? ''
        const params = new Map()
        for (const m of source.matchAll(/params\.(\w+)(?:\s*\|\s*default\(\s*['"]?([^'",)]*))?/gi))
            if (!m[1].startsWith('_')) params.set(m[1].toUpperCase(), m[2])
        const wrap = el('span', {}, el('button', { textContent: name.replace(/_/g, ' '), onclick: () => gcode(name) }))
        if (params.size) wrap.append(el('button', { textContent: '▾', ariaLabel: name + ' parameters', onclick: async () => {
            const values = await ask(name, 'Send', [...params])
            if (values) gcode([name, ...values.map(([k, v]) => `${k}=${/\s/.test(v) ? `"${v}"` : v}`)].join(' '))
        } }))
        return wrap
    }))
}

function drawTemps() {
    const names = [...new Set([...printer.heaters.available_heaters, ...printer.heaters.available_sensors])]
    rows = new Map(names.map((o, i) => {
        const now = el('td')
        const goal = el('td')
        let input
        if (printer[o].target != null) {
            input = el('input', { type: 'number', min: 0, ariaLabel: label(o) + ' target', onchange: () => gcode(/^temperature_fan/.test(o) ? `SET_TEMPERATURE_FAN_TARGET TEMPERATURE_FAN=${o.split(' ')[1]} TARGET=${+input.value}` : `SET_HEATER_TEMPERATURE HEATER=${o.replace(/^heater_generic /, '')} TARGET=${+input.value}`) })
            goal.append(input)
        }
        const color = COLORS[i % COLORS.length]
        const dot = el('i')
        dot.style.background = color
        return [o, { now, input, color, tr: el('tr', {}, el('td', {}, dot, label(o)), now, goal) }]
    }))
    $('temps').replaceChildren(...[...rows.values()].map((r) => r.tr))
}

function drawChart() {
    if (document.hidden) return
    const width = $('chart').clientWidth
    $('chart').setAttribute('viewBox', `0 0 ${width} 200`)
    const all = [...rows].map(([o, r]) => [r.color, history[o] ?? []])
    const top = Math.max(50, ...all.flatMap(([, v]) => v)) * 1.1
    $('chart').innerHTML = [0.25, 0.5, 0.75].map((f) => `<path d="M0 ${200 * f}H${width}" stroke="#333"/><text x="2" y="${200 * f - 3}" fill="#888" font-size="11">${Math.round(top * (1 - f))}°</text>`).join('') +
        all.map(([color, v]) => {
            const step = Math.max(1, Math.floor(v.length / 300))
            const points = v.filter((_, i) => i % step === 0).map((t, i, a) => `${((width * i) / Math.max(1, a.length - 1)).toFixed(1)},${(200 * (1 - t / top)).toFixed(1)}`)
            return `<polyline fill="none" stroke="${color}" stroke-width="1.5" points="${points.join(' ')}"/>`
        }).join('')
}

function update(status) {
    for (const [o, v] of Object.entries(status)) printer[o] = { ...printer[o], ...v }
    for (const [o, r] of rows ?? []) {
        if (!(o in status)) continue
        r.now.textContent = printer[o].temperature == null ? '-' : printer[o].temperature.toFixed(1) + '°C'
        if (r.input && document.activeElement !== r.input) r.input.value = Math.round(printer[o].target)
    }
    const job = printer.print_stats ?? {}
    const busy = job.state === 'printing' || job.state === 'paused'
    if (job.state) $('state').textContent = job.state[0].toUpperCase() + job.state.slice(1) + (busy ? ` ${Math.round(100 * (printer.virtual_sdcard?.progress ?? 0))}%` : '')
    $('job').hidden = !busy
    $('file').textContent = job.filename ?? ''
    $('bar').value = printer.virtual_sdcard?.progress ?? 0
    $('pause').hidden = job.state !== 'printing'
    $('resume').hidden = job.state !== 'paused'
}

async function loadPrinter() {
    const info = await call('printer.info')
    $('name').textContent = document.title = info.hostname
    if (info.state !== 'ready') {
        $('state').textContent = 'Klipper: ' + info.state
        log(info.state_message)
        return
    }
    const [{ objects }, { status: found }, store] = await Promise.all([
        call('printer.objects.list'),
        call('printer.objects.query', { objects: { heaters: null, configfile: ['settings'] } }),
        call('server.temperature_store'),
    ])
    const { available_heaters, available_sensors } = found.heaters
    const { status } = await call('printer.objects.subscribe', {
        objects: {
            print_stats: null,
            virtual_sdcard: ['progress'],
            ...Object.fromEntries([...available_heaters, ...available_sensors].map((o) => [o, ['temperature', 'target']])),
        },
    })
    printer = { heaters: found.heaters }
    history = Object.fromEntries(Object.entries(store).map(([o, v]) => [o, (v.temperatures ?? []).map((t) => t ?? 0)]))
    for (const [o, v] of Object.entries(status)) printer[o] = v
    drawTemps()
    drawMacros(objects, found.configfile.settings)
    update(status)
    drawChart()
}

async function loadCamera() {
    const cam = (await call('server.webcams.list')).webcams.find((c) => c.enabled)
    $('camera').hidden = !cam
    if (!cam) return
    $('cam').style.aspectRatio = cam.aspect_ratio.replace(':', '/')
    $('cam').style.transform = `scale(${cam.flip_horizontal ? -1 : 1}, ${cam.flip_vertical ? -1 : 1}) rotate(${cam.rotation}deg)`
    stream = cam.stream_url
    showCamera()
}

// A page in the background would keep the camera running.
function showCamera() {
    if (!stream) return
    if (document.hidden) $('cam').removeAttribute('src')
    else $('cam').src = stream
}

function connect() {
    ws = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/websocket`)
    nextId = 0
    waits = new Map()
    printer = {}
    ws.onopen = () => {
        loadCamera().catch((e) => log(e.message))
        loadPrinter().catch((e) => log(e.message))
    }
    ws.onmessage = ({ data }) => {
        const m = JSON.parse(data)
        if (m.id !== undefined) {
            const w = waits.get(m.id)
            waits.delete(m.id)
            if (m.error) w?.reject(m.error)
            else w?.resolve(m.result)
        } else if (m.method === 'notify_status_update') update(m.params[0])
        else if (m.method === 'notify_gcode_response') log(m.params[0])
        else if (m.method === 'notify_klippy_ready') loadPrinter().catch((e) => log(e.message))
        else if (/^notify_klippy_(shutdown|disconnected)$/.test(m.method)) $('state').textContent = 'Klipper: ' + m.method.slice(14)
    }
    ws.onclose = () => {
        $('state').textContent = 'Connection lost, trying again'
        rows?.forEach((r) => (r.now.textContent = '-'))
        setTimeout(connect, 2000)
    }
}

let ticks = 0
setInterval(() => {
    if (!rows || ws.readyState !== 1) return
    for (const o of rows.keys()) (history[o] = [...(history[o] ?? []), printer[o].temperature ?? 0].slice(-1200))
    if (++ticks % 5 === 0) drawChart()
}, 1000)
document.addEventListener('visibilitychange', () => {
    showCamera()
    if (rows) drawChart()
})

$('stop').onclick = async () => (await ask('Emergency stop?', 'Stop now')) && call('printer.emergency_stop').catch((e) => log(e.message))
$('cancel').onclick = async () => (await ask('Cancel this print?', 'Cancel print')) && call('printer.print.cancel').catch((e) => log(e.message))
$('pause').onclick = () => call('printer.print.pause').catch((e) => log(e.message))
$('resume').onclick = () => call('printer.print.resume').catch((e) => log(e.message))
connect()
