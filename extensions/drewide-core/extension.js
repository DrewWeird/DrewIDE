// DrewIDE Core — first-run setup and self-repair. Plain CommonJS, no dependencies.
'use strict';

const vscode = require('vscode');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { Readable } = require('stream');
const { pipeline } = require('stream/promises');

// Written into the user's settings.json once, only for keys the user has not set.
// (Application-scoped settings can't be contributed as extension defaults.)
const RECOMMENDED_SETTINGS = {
	// Privacy — VSCodium already strips telemetry; these make it explicit and cover extensions.
	'telemetry.telemetryLevel': 'off',
	'telemetry.feedback.enabled': false,
	'workbench.enableExperiments': false,
	'workbench.settings.enableNaturalLanguageSearch': false,
	'dotnetAcquisitionExtension.enableTelemetry': false,
	'chat.disableAIFeatures': true,
	// Updates — DrewIDE has no update server; extensions update when you choose.
	'update.mode': 'none',
	'extensions.autoUpdate': false,
	'extensions.autoCheckUpdates': true,
	// Look & feel — Sakura Noir brand guide.
	'workbench.colorTheme': 'Sakura Noir',
	'editor.fontFamily': "'JetBrains Mono', Menlo, Monaco, 'Courier New', monospace",
	'editor.fontLigatures': true,
	// Interface font (setting added by VSCodium's 00-ui-custom-font patch).
	'workbench.experimental.fontFamily': "Inter, -apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif",
	'terminal.integrated.fontFamily': "'JetBrains Mono', Menlo, monospace",
	// Python — basedpyright provides language features.
	'python.languageServer': 'None',
};

const STATE_SETTINGS_APPLIED = 'drewide.recommendedSettingsHandled'; // keys already applied/skipped
const STATE_INSTALLED = 'drewide.bundledInstalled'; // ids DrewIDE has installed at least once

let log;
// Extensions installed in this session: VS Code's extension list only reflects them after a
// reload (it can still point at a folder the install just replaced), so don't judge them yet.
const installedThisSession = new Set();

function bundledDir() {
	return path.join(vscode.env.appRoot, 'drewide-bundled');
}

function readManifest() {
	try {
		return JSON.parse(fs.readFileSync(path.join(bundledDir(), 'manifest.json'), 'utf8'));
	} catch (err) {
		log.warn(`No bundled extension manifest: ${err.message}`);
		return [];
	}
}

/** Resolves a Node module path the way require() would (file, .js, /index.js). */
function resolveModule(p) {
	for (const candidate of [p, `${p}.js`, path.join(p, 'index.js')]) {
		try {
			if (fs.statSync(candidate).isFile()) { return candidate; }
		} catch { /* try next */ }
	}
	return undefined;
}

/**
 * Returns a reason string if an installed extension is missing its code, else undefined.
 * Follows the entry file's relative require()s one level, because some packages ship a tiny
 * loader (e.g. Azure's main.js -> ./dist/extension.bundle) and broken builds omit the target.
 */
function findBrokenReason(extension) {
	const main = extension.packageJSON && extension.packageJSON.main;
	if (!main) { return undefined; }
	const entry = resolveModule(path.join(extension.extensionPath, main));
	if (!entry) { return `entry file '${main}' is missing`; }
	let source = '';
	try { source = fs.readFileSync(entry, 'utf8'); } catch { return undefined; }
	if (source.length > 64 * 1024) { return undefined; } // a real bundle, not a loader
	const re = /require\(\s*['"](\.{1,2}\/[^'"]+)['"]\s*\)/g;
	let match;
	while ((match = re.exec(source))) {
		if (!resolveModule(path.join(path.dirname(entry), match[1]))) {
			return `'${path.basename(entry)}' requires '${match[1]}', which is missing`;
		}
	}
	return undefined;
}

async function sha256File(file) {
	const hash = crypto.createHash('sha256');
	await pipeline(fs.createReadStream(file), hash);
	return hash.digest('hex');
}

/**
 * Downloads a manifest item's VSIX into the extension's storage folder and checks it against the
 * SHA-256 recorded at build time (when the package was also checked for its code).
 */
async function downloadVerified(context, item) {
	const dir = path.join(context.globalStorageUri.fsPath, 'downloads');
	fs.mkdirSync(dir, { recursive: true });
	const file = path.join(dir, `${item.id}-${item.version}.vsix`);
	if (fs.existsSync(file) && await sha256File(file) === item.sha256) { return file; }

	const response = await fetch(item.url, { redirect: 'follow' });
	if (!response.ok || !response.body) {
		throw new Error(`download failed (HTTP ${response.status}) from ${item.url}`);
	}
	const partial = `${file}.part`;
	await pipeline(Readable.fromWeb(response.body), fs.createWriteStream(partial));
	const actual = await sha256File(partial);
	if (actual !== item.sha256) {
		fs.rmSync(partial, { force: true });
		throw new Error(`checksum mismatch for ${item.id}@${item.version} (expected ${item.sha256}, got ${actual}) — refusing to install`);
	}
	fs.renameSync(partial, file);
	return file;
}

/** Installs a manifest item: bundled VSIX from the app, or a verified download. */
async function installVsix(context, item) {
	let file;
	if (item.file) {
		file = path.join(bundledDir(), item.file);
		if (item.sha256 && await sha256File(file) !== item.sha256) {
			throw new Error(`bundled ${item.file} does not match its build-time checksum`);
		}
	} else {
		file = await downloadVerified(context, item);
	}
	await vscode.commands.executeCommand('workbench.extensions.installExtension', vscode.Uri.file(file));
	if (!item.file) { fs.rmSync(file, { force: true }); } // the installed copy is all we need
}

function describe(item) {
	return item.size ? `${item.id} (${Math.round(item.size / 1048576)} MB)` : item.id;
}

/** Installs bundled extensions that are not installed yet (skipping ones the user removed). */
async function installBundled(context, { force = false } = {}) {
	const manifest = readManifest();
	const installedBefore = new Set(context.globalState.get(STATE_INSTALLED, []));
	const missing = manifest.filter(item =>
		!vscode.extensions.getExtension(item.id) && (force || !installedBefore.has(item.id)));
	if (missing.length === 0) { return 0; }

	let done = 0;
	const failed = [];
	await vscode.window.withProgress({
		location: vscode.ProgressLocation.Notification,
		title: 'DrewIDE: setting up extensions',
	}, async progress => {
		for (const [index, item] of missing.entries()) {
			progress.report({
				message: `${item.file ? 'installing' : 'downloading'} ${describe(item)} — ${index + 1}/${missing.length}`,
				increment: 100 / missing.length,
			});
			try {
				await installVsix(context, item);
				installedBefore.add(item.id);
				installedThisSession.add(item.id);
				done++;
				log.info(`Installed ${item.id}@${item.version}${item.file ? ' (bundled)' : ' (downloaded, checksum ok)'}`);
			} catch (err) {
				failed.push(item.id);
				log.error(`Failed to install ${item.id}: ${err.message || err}`);
			}
		}
	});
	await context.globalState.update(STATE_INSTALLED, [...installedBefore]);
	if (failed.length) {
		const choice = await vscode.window.showWarningMessage(
			`DrewIDE could not set up ${failed.length} extension${failed.length === 1 ? '' : 's'} ` +
			`(${failed.join(', ')}). Check your internet connection and retry.`, 'Retry', 'Show Log');
		if (choice === 'Retry') { return done + await installBundled(context, { force: true }); }
		if (choice === 'Show Log') { log.show(); }
	}
	return done;
}

/** Reinstalls the bundled known-good version of any bundled extension whose code is missing. */
async function repairBundled(context, { interactive = false } = {}) {
	const repaired = [];
	for (const item of readManifest()) {
		const extension = vscode.extensions.getExtension(item.id);
		if (!extension || installedThisSession.has(item.id)) { continue; }
		const reason = findBrokenReason(extension);
		if (!reason) { continue; }
		log.warn(`${item.id}@${extension.packageJSON.version} is broken (${reason}); reinstalling pinned ${item.version}`);
		try {
			await installVsix(context, item);
			installedThisSession.add(item.id);
			repaired.push(`${item.id} ${extension.packageJSON.version} → ${item.version}`);
		} catch (err) {
			log.error(`Repair of ${item.id} failed: ${err.message || err}`);
		}
	}
	if (repaired.length) {
		vscode.window.showWarningMessage(
			`DrewIDE replaced broken extension builds with known-good versions: ${repaired.join(', ')}. ` +
			'Avoid updating these until the publisher fixes the release.');
	} else if (interactive) {
		vscode.window.showInformationMessage('DrewIDE: all bundled extensions are intact.');
	}
	return repaired.length;
}

/**
 * Writes each recommended setting once, unless the user already set it. Settings contributed by
 * extensions that aren't installed yet (first launch) don't exist yet, so they stay pending and
 * are applied on a later launch.
 */
async function applyRecommendedSettings(context, { force = false } = {}) {
	const handled = new Set(force ? [] : context.globalState.get(STATE_SETTINGS_APPLIED, []));
	const config = vscode.workspace.getConfiguration();
	const pending = [];
	for (const [key, value] of Object.entries(RECOMMENDED_SETTINGS)) {
		if (handled.has(key)) { continue; }
		const inspected = config.inspect(key);
		if (!inspected || inspected.defaultValue === undefined) { pending.push(key); continue; } // not registered yet
		if (inspected.globalValue === undefined) {
			try {
				await config.update(key, value, vscode.ConfigurationTarget.Global);
			} catch (err) {
				log.warn(`Could not set ${key}: ${err.message || err}`);
				pending.push(key);
				continue;
			}
		} // else: respect the user's own value
		handled.add(key);
	}
	if (pending.length) { log.info(`Settings pending until their extensions load: ${pending.join(', ')}`); }
	await context.globalState.update(STATE_SETTINGS_APPLIED, [...handled]);
}

async function offerReload(count) {
	if (count === 0) { return; }
	const choice = await vscode.window.showInformationMessage(
		`DrewIDE set up ${count} extension${count === 1 ? '' : 's'}. Reload to finish?`, 'Reload');
	if (choice === 'Reload') {
		await vscode.commands.executeCommand('workbench.action.reloadWindow');
	}
}

async function activate(context) {
	log = vscode.window.createOutputChannel('DrewIDE', { log: true });
	context.subscriptions.push(
		log,
		vscode.commands.registerCommand('drewide.installBundledExtensions', async () =>
			offerReload(await installBundled(context, { force: true }))),
		vscode.commands.registerCommand('drewide.repairBundledExtensions', async () =>
			offerReload(await repairBundled(context, { interactive: true }))),
		vscode.commands.registerCommand('drewide.applyRecommendedSettings', () =>
			applyRecommendedSettings(context, { force: true })),
	);

	try {
		await applyRecommendedSettings(context);
		const changed = (await installBundled(context)) + (await repairBundled(context));
		await offerReload(changed);
	} catch (err) {
		log.error(`Setup failed: ${err.stack || err}`);
	}
}

function deactivate() { }

module.exports = { activate, deactivate, findBrokenReason, downloadVerified };
