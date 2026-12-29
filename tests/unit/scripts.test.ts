import { afterEach, beforeEach, describe, expect, test } from 'bun:test'
import {
	chmodSync,
	cpSync,
	existsSync,
	mkdirSync,
	mkdtempSync,
	readFileSync,
	rmSync,
	writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

// Runs the real scripts in a temporary home and project, with fake commands first on PATH.
const FIRST = '11111111-1111-1111-1111-111111111111'
const SECOND = '22222222-2222-2222-2222-222222222222'

let root: string
let home: string
let project: string
let bin: string

function fake(name: string, body: string) {
	const path = join(bin, name)
	writeFileSync(path, `#!/bin/bash\necho "${name} $*" >> "${root}/calls"\n${body}\n`)
	chmodSync(path, 0o755)
}

function run(script: string, env: Record<string, string> = {}) {
	const result = Bun.spawnSync(['/bin/bash', join(project, 'scripts', script)], {
		cwd: project,
		env: { HOME: home, PATH: `${bin}:/usr/bin:/bin`, ...env },
		stdin: 'ignore',
	})
	return { code: result.exitCode, out: `${result.stdout}${result.stderr}` }
}

const calls = () =>
	existsSync(join(root, 'calls')) ? readFileSync(join(root, 'calls'), 'utf8') : ''
const dotenv = (text: string) => writeFileSync(join(project, '.env'), text)
const tunnels = (text: string) => writeFileSync(join(root, 'tunnels'), text)
const tunnelConfig = () => join(home, '.cloudflared', 'config-macos-mcp.yml')

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'macos-mcp-scripts-'))
	home = join(root, 'home')
	project = join(root, 'project')
	bin = join(root, 'bin')
	mkdirSync(join(home, '.cloudflared'), { recursive: true })
	mkdirSync(join(home, 'Library', 'LaunchAgents'), { recursive: true })
	mkdirSync(project)
	mkdirSync(bin)
	cpSync(join(import.meta.dir, '../../scripts'), join(project, 'scripts'), { recursive: true })
	writeFileSync(join(home, '.cloudflared', 'cert.pem'), '')
	tunnels('')
	fake(
		'cloudflared',
		`case "$2 $3" in
  "list "*) [ ! -f "${root}/list-fails" ] || exit 1; echo "ID NAME CREATED CONNECTIONS"; cat "${root}/tunnels" ;;
  "create "*) echo "${SECOND} $3 2026-01-01T00:00:00Z" >> "${root}/tunnels"; touch "$HOME/.cloudflared/${SECOND}.json" ;;
  "route dns") [ ! -f "${root}/dns-fails" ] || { echo "record already exists" >&2; exit 1; } ;;
esac`,
	)
	for (const name of ['bun', 'brew', 'launchctl', 'sleep']) fake(name, 'exit 0')
	fake('curl', `echo '{"ok":true}'`)
})

afterEach(() => rmSync(root, { recursive: true, force: true }))

describe('tunnel-setup.sh', () => {
	test('reuses the default tunnel of this Mac, not one whose name only starts the same', () => {
		dotenv('TUNNEL_HOSTNAME=first.example.com\n')
		tunnels(`${SECOND} macos-mcp-second x\n${FIRST} macos-mcp x\n`)
		writeFileSync(join(home, '.cloudflared', `${FIRST}.json`), '')
		const { code, out } = run('tunnel-setup.sh')
		expect(out).toContain('Setup Complete')
		expect(code).toBe(0)
		expect(calls()).not.toContain('tunnel create')
		expect(calls()).toContain(`tunnel route dns ${FIRST} first.example.com`)
		const config = readFileSync(tunnelConfig(), 'utf8')
		expect(config).toContain(`tunnel: ${FIRST}\n`)
		expect(config).toContain('hostname: first.example.com')
	})

	test('creates a tunnel with the name from .env next to the first one', () => {
		dotenv('TUNNEL_HOSTNAME=second.example.com\nTUNNEL_NAME=macos-mcp-second\n')
		tunnels(`${FIRST} macos-mcp x\n`)
		expect(run('tunnel-setup.sh').code).toBe(0)
		expect(calls()).toContain('tunnel create macos-mcp-second')
		expect(calls()).toContain(`tunnel route dns ${SECOND} second.example.com`)
		expect(readFileSync(tunnelConfig(), 'utf8')).toContain(`tunnel: ${SECOND}\n`)
	})

	test('the environment wins over .env', () => {
		dotenv('TUNNEL_HOSTNAME=file.example.com\nTUNNEL_NAME=from-file\n')
		const env = { TUNNEL_HOSTNAME: 'env.example.com', TUNNEL_NAME: 'from-env' }
		expect(run('tunnel-setup.sh', env).code).toBe(0)
		expect(calls()).toContain('tunnel create from-env')
		expect(calls()).toContain('env.example.com')
		expect(calls()).not.toContain('file.example.com')
	})

	test('stops if the tunnel belongs to another Mac', () => {
		dotenv('TUNNEL_HOSTNAME=second.example.com\n')
		tunnels(`${FIRST} macos-mcp x\n`)
		const { code, out } = run('tunnel-setup.sh')
		expect(code).toBe(1)
		expect(out).toContain('belongs to another Mac')
		expect(calls()).not.toContain('route dns')
		expect(existsSync(tunnelConfig())).toBe(false)
	})

	test('stops if the DNS route fails, without writing a config', () => {
		dotenv('TUNNEL_HOSTNAME=first.example.com\nTUNNEL_NAME=macos-mcp-second\n')
		writeFileSync(join(root, 'dns-fails'), '')
		const { code, out } = run('tunnel-setup.sh')
		expect(code).toBe(1)
		expect(out).toContain('record already exists')
		expect(existsSync(tunnelConfig())).toBe(false)
	})

	test('creates nothing if the tunnel list cannot be read', () => {
		dotenv('TUNNEL_HOSTNAME=first.example.com\n')
		writeFileSync(join(root, 'list-fails'), '')
		expect(run('tunnel-setup.sh').code).not.toBe(0)
		expect(calls()).not.toContain('tunnel create')
	})

	test.each(['PORT=3847\n', 'TUNNEL_HOSTNAME=mac.example.com\n'])(
		'needs a real hostname (%j)',
		(env) => {
			dotenv(env)
			const { code, out } = run('tunnel-setup.sh')
			expect(code).toBe(1)
			expect(out).toContain('Set TUNNEL_HOSTNAME')
			expect(calls()).toBe('')
		},
	)
})

describe('install.sh', () => {
	const env = () => readFileSync(join(project, '.env'), 'utf8')

	test('writes the hostname and tunnel name to a new .env', () => {
		const given = { TUNNEL_HOSTNAME: 'second.example.com', TUNNEL_NAME: 'macos-mcp-second' }
		expect(run('install.sh', given).code).toBe(0)
		expect(env()).toMatch(/^AGENT_TOKEN=[0-9a-f]{64}$/m)
		expect(env()).toContain('\nTUNNEL_HOSTNAME=second.example.com\nTUNNEL_NAME=macos-mcp-second\n')
	})

	test('adds a missing hostname to an existing .env and keeps the rest', () => {
		dotenv('AGENT_TOKEN=keep-me')
		expect(run('install.sh', { TUNNEL_HOSTNAME: 'first.example.com' }).code).toBe(0)
		expect(env()).toBe('AGENT_TOKEN=keep-me\nTUNNEL_HOSTNAME=first.example.com\n')
	})

	test('leaves a complete .env alone', () => {
		const complete = 'AGENT_TOKEN=keep-me\nTUNNEL_HOSTNAME=first.example.com\n'
		dotenv(complete)
		expect(run('install.sh', { TUNNEL_HOSTNAME: 'other.example.com' }).code).toBe(0)
		expect(env()).toBe(complete)
	})

	test('says what is missing if there is no hostname and nobody to ask', () => {
		const { code, out } = run('install.sh')
		expect(code).toBe(0)
		expect(out).toContain('Set TUNNEL_HOSTNAME in .env')
	})
})

test('launchd-install.sh uses the installed cloudflared and finds Homebrew tools', () => {
	dotenv('')
	writeFileSync(tunnelConfig(), '')
	expect(run('launchd-install.sh').code).toBe(0)
	const plist = (name: string) =>
		readFileSync(join(home, 'Library', 'LaunchAgents', `com.macos-mcp.${name}.plist`), 'utf8')
	expect(plist('tunnel')).toContain(`<string>${join(bin, 'cloudflared')}</string>`)
	expect(plist('agent')).toMatch(/<string>[^<]*\/opt\/homebrew\/bin:[^<]*<\/string>/)
})
