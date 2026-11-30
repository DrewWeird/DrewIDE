// DrewIDE Core — first-run setup and self-repair. Plain CommonJS, no dependencies.
'use strict';

const vscode = require('vscode');
const fs = require('fs');
const path = require('path');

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

const STATE_SETTINGS_APPLIED = 'drewide.recommendedSettingsApplied';
const STATE_INSTALLED = 'drewide.bundledInstalled'; // ids DrewIDE has installed at least once

let log;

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

async function installVsix(item) {
	const vsix = vscode.Uri.file(path.join(bundledDir(), item.file));
	await vscode.commands.executeCommand('workbench.extensions.installExtension', vsix);
}

/** Installs bundled extensions that are not installed yet (skipping ones the user removed). */
async function installBundled(context, { force = false } = {}) {
	const manifest = readManifest();
	const installedBefore = new Set(context.globalState.get(STATE_INSTALLED, []));
	const missing = manifest.filter(item =>
		!vscode.extensions.getExtension(item.id) && (force || !installedBefore.has(item.id)));
	if (missing.length === 0) { return 0; }

	let done = 0;
	await vscode.window.withProgress({
		location: vscode.ProgressLocation.Notification,
		title: 'DrewIDE: installing bundled extensions',
	}, async progress => {
		for (const item of missing) {
			progress.report({ message: item.id, increment: 100 / missing.length });
			try {
				await installVsix(item);
				installedBefore.add(item.id);
				done++;
				log.info(`Installed ${item.id}@${item.version}`);
			} catch (err) {
				log.error(`Failed to install ${item.id}: ${err.message || err}`);
			}
		}
	});
	await context.globalState.update(STATE_INSTALLED, [...installedBefore]);
	return done;
}

/** Reinstalls the bundled known-good version of any bundled extension whose code is missing. */
async function repairBundled({ interactive = false } = {}) {
	const repaired = [];
	for (const item of readManifest()) {
		const extension = vscode.extensions.getExtension(item.id);
		if (!extension) { continue; }
		const reason = findBrokenReason(extension);
		if (!reason) { continue; }
		log.warn(`${item.id}@${extension.packageJSON.version} is broken (${reason}); reinstalling bundled ${item.version}`);
		try {
			await installVsix(item);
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

async function applyRecommendedSettings(context, { force = false } = {}) {
	if (!force && context.globalState.get(STATE_SETTINGS_APPLIED)) { return; }
	const config = vscode.workspace.getConfiguration();
	for (const [key, value] of Object.entries(RECOMMENDED_SETTINGS)) {
		const inspected = config.inspect(key);
		if (inspected && inspected.globalValue !== undefined) { continue; } // respect the user's choice
		try {
			await config.update(key, value, vscode.ConfigurationTarget.Global);
		} catch (err) {
			log.warn(`Could not set ${key}: ${err.message || err}`);
		}
	}
	await context.globalState.update(STATE_SETTINGS_APPLIED, true);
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
			offerReload(await repairBundled({ interactive: true }))),
		vscode.commands.registerCommand('drewide.applyRecommendedSettings', () =>
			applyRecommendedSettings(context, { force: true })),
	);

	try {
		await applyRecommendedSettings(context);
		const changed = (await installBundled(context)) + (await repairBundled());
		await offerReload(changed);
	} catch (err) {
		log.error(`Setup failed: ${err.stack || err}`);
	}
}

function deactivate() { }

module.exports = { activate, deactivate, findBrokenReason };
