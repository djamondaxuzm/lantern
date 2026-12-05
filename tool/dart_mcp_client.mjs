// A small stdio MCP client for the official SDK-bundled Dart/Flutter server.
// The app is tested through MCP tools/call, not by invoking flutter test here.
import {spawn} from 'node:child_process';
import {mkdir, readFile, writeFile} from 'node:fs/promises';
import {createInterface} from 'node:readline';
import path from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';

const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const flutterRoot = process.env.FLUTTER_ROOT || path.resolve(projectRoot, '../../tools/flutter');
const dartRoot = path.join(flutterRoot, 'bin/cache/dart-sdk');
const dart = process.env.DART_EXECUTABLE || path.join(dartRoot, 'bin', process.platform === 'win32' ? 'dart.exe' : 'dart');
const rootUri = pathToFileURL(projectRoot).href;
const discoverOnly = process.argv.includes('--discover');
const runtimeOnly = process.argv.includes('--runtime');
const packagingOnly = process.argv.includes('--packaging');
const securityOnly = process.argv.includes('--security');
const uiOnly = process.argv.includes('--ui');
const nativeSecurityOnly = process.argv.includes('--native-security');
const focusedTests = process.argv.filter(argument => argument.startsWith('--test-path=')).map(argument => argument.slice('--test-path='.length));
const testNames = process.argv.filter(argument => argument.startsWith('--test-name=')).map(argument => argument.slice('--test-name='.length));
if (focusedTests.some(target => !/^(test|tool)\/[a-zA-Z0-9_./-]+$/.test(target) || target.split('/').includes('..'))) throw new Error('Focused tests must be relative test/ or tool/ paths within this project.');
const outputPath = path.join(projectRoot, 'outputs/validation', discoverOnly ? 'dart-mcp-discovery.json' : nativeSecurityOnly ? 'dart-mcp-native-security.json' : runtimeOnly ? 'dart-mcp-runtime.json' : packagingOnly ? 'dart-mcp-packaging.json' : securityOnly ? 'dart-mcp-security.json' : uiOnly ? 'dart-mcp-ui.json' : focusedTests.length ? 'dart-mcp-focused.json' : 'dart-mcp-checks.json');
const log = {
  startedAt: new Date().toISOString(),
  projectRoot,
  serverCommand: {executable: dart, arguments: ['mcp-server', '--flutter-sdk', flutterRoot, '--dart-sdk', dartRoot, '--enable=run_tests', '--enable=launch_app', '--enable=stop_app', '--enable=list_devices', '--enable=list_running_apps', '--enable=get_app_logs']},
  transcript: [],
  checks: [],
  stderr: [],
};
const child = spawn(dart, log.serverCommand.arguments, {
  cwd: projectRoot,
  env: {
    ...process.env,
    CI: 'true',
    FLUTTER_SUPPRESS_ANALYTICS: 'true',
    PUB_CACHE: process.env.PUB_CACHE || path.resolve(flutterRoot, '../pub-cache'),
    PATH: `${path.join(flutterRoot, 'bin')}${path.delimiter}${process.env.PATH || ''}`,
  },
  stdio: ['pipe', 'pipe', 'pipe'],
  windowsHide: true,
});
let nextId = 1;
const pending = new Map();
let childExited = false;
let launchedPid;

function send(message) {
  log.transcript.push({at: new Date().toISOString(), direction: 'client-to-server', message});
  child.stdin.write(`${JSON.stringify(message)}\n`);
}

function request(method, params = {}, timeoutMs = 180000) {
  const id = nextId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`MCP request timed out: ${method}`));
    }, timeoutMs);
    pending.set(id, {resolve, reject, timer});
    send({jsonrpc: '2.0', id, method, params});
  });
}

function failPending(error) {
  for (const {reject, timer} of pending.values()) {
    clearTimeout(timer);
    reject(error);
  }
  pending.clear();
}

async function callTool(name, args, timeoutMs = 180000) {
  if (!log.tools.some(tool => tool.name === name)) throw new Error(`Server did not advertise tool: ${name}`);
  const started = Date.now();
  const result = await request('tools/call', {name, arguments: args}, timeoutMs);
  log.checks.push({tool: name, arguments: args, durationMs: Date.now() - started, result});
  const text = (result.content || []).filter(item => item.type === 'text').map(item => item.text).join('\n');
  // The official server deliberately uses isError=false for a command that
  // executed but returned a nonzero exit status. That is still a failed check.
  if (result.isError || text.includes('returned a non-zero exit code')) throw new Error(`MCP ${name} failed: ${JSON.stringify(result)}`);
  return result;
}

function toolText(result) {
  return (result.content || []).filter(item => item.type === 'text').map(item => item.text).join('\n');
}

function widgetTypes(tree) {
  const types = new Set();
  const queue = [tree];
  while (queue.length) {
    const node = queue.pop();
    if (node.widgetRuntimeType) types.add(node.widgetRuntimeType);
    if (Array.isArray(node.children)) queue.push(...node.children);
  }
  return types;
}

const stdout = createInterface({input: child.stdout});
stdout.on('line', line => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    log.stderr.push(`Non-protocol stdout: ${line}`);
    return;
  }
  log.transcript.push({at: new Date().toISOString(), direction: 'server-to-client', message});
  if (message.method && message.id !== undefined) {
    if (message.method === 'roots/list') {
      send({jsonrpc: '2.0', id: message.id, result: {roots: [{uri: rootUri, name: 'Cashflow'}]}});
    } else if (message.method === 'ping') {
      send({jsonrpc: '2.0', id: message.id, result: {}});
    } else {
      send({jsonrpc: '2.0', id: message.id, error: {code: -32601, message: `Unsupported client method: ${message.method}`}});
    }
    return;
  }
  const waiter = pending.get(message.id);
  if (!waiter) return;
  pending.delete(message.id);
  clearTimeout(waiter.timer);
  if (message.error) waiter.reject(new Error(JSON.stringify(message.error)));
  else waiter.resolve(message.result);
});
child.stderr.setEncoding('utf8');
child.stderr.on('data', text => log.stderr.push(text));
child.on('error', failPending);
child.on('exit', (code, signal) => {
  childExited = true;
  log.serverExit = {code, signal};
  failPending(new Error(`Dart MCP server exited: code=${code}, signal=${signal}`));
});
child.stdin.on('error', failPending);

try {
  log.initialize = await request('initialize', {
    protocolVersion: '2025-06-18',
    capabilities: {roots: {listChanged: true}},
    clientInfo: {name: 'cashflow-validation', version: '0.1.0'},
  });
  send({jsonrpc: '2.0', method: 'notifications/initialized'});
  log.tools = [];
  let cursor;
  do {
    const page = await request('tools/list', cursor ? {cursor} : {});
    log.tools.push(...page.tools);
    cursor = page.nextCursor;
  } while (cursor);
  if (!discoverOnly && !runtimeOnly && !nativeSecurityOnly) {
    await callTool('roots', {command: 'add', uris: [rootUri]});
    const analysisPaths = packagingOnly ? ['tool/portable_runtime_test.dart'] : securityOnly ? ['lib/security', 'test/security'] : uiOnly ? ['lib/ui', 'lib/domain/bank_connection_preview.dart', 'test/ui'] : focusedTests.length ? focusedTests : ['lib', 'test'];
    const analysis = await callTool('analyze_files', {roots: [{root: rootUri, paths: analysisPaths}], applyFixes: false});
    if (toolText(analysis).trim() !== 'No errors') throw new Error('Analyzer reported diagnostics; inspect the MCP transcript.');
    const eventFile = `outputs/validation/dart-mcp-test-events-${Date.now()}.ndjson`;
    log.testEventsPath = path.join(projectRoot, eventFile);
    await mkdir(path.dirname(log.testEventsPath), {recursive: true});
    await callTool('run_tests', {
      roots: [{root: rootUri, paths: packagingOnly ? ['tool/portable_runtime_test.dart'] : securityOnly ? ['test/security'] : uiOnly ? ['test/ui'] : focusedTests.length ? focusedTests : ['test']}],
      arguments: {reporter: 'json', 'file-reporter': `json:${eventFile}`, ...(testNames.length ? {'plain-name': testNames} : {})},
    }, testNames.length ? 120000 : 300000);
    const events = (await readFile(log.testEventsPath, 'utf8')).split(/\r?\n/).filter(Boolean).map(line => JSON.parse(line));
    const completion = events.findLast(event => event.type === 'done');
    const tests = events.filter(event => event.type === 'testDone' && !event.hidden);
    log.testSummary = {
      passed: tests.filter(event => event.result === 'success' && !event.skipped).length,
      failed: tests.filter(event => event.result !== 'success').length,
      skipped: tests.filter(event => event.skipped).length,
      success: completion?.success === true,
    };
    if (!log.testSummary.success || log.testSummary.failed > 0 || log.testSummary.passed === 0) {
      throw new Error(`Tests did not pass: ${JSON.stringify(log.testSummary)}`);
    }
  } else if (runtimeOnly || nativeSecurityOnly) {
    await callTool('roots', {command: 'add', uris: [rootUri]});
    if (nativeSecurityOnly) {
      const analysis = await callTool('analyze_files', {roots: [{root: rootUri, paths: ['tool/security_native_probe.dart']}], applyFixes: false});
      if (toolText(analysis).trim() !== 'No errors') throw new Error('Native probe analyzer reported diagnostics.');
    }
    const devices = await callTool('list_devices', {});
    const windows = devices.structuredContent?.devices?.find(device => device.id === 'windows');
    if (!windows) throw new Error('The MCP server did not discover a Windows device.');
    const launch = await callTool('launch_app', {root: rootUri, device: windows.id, args: ['--debug'], ...(nativeSecurityOnly ? {target: 'tool/security_native_probe.dart'} : {}), timeout: 240000}, 260000);
    launchedPid = launch.structuredContent?.pid;
    const dtdUri = launch.structuredContent?.dtdUri;
    const appUri = launch.structuredContent?.appUri;
    if (!launchedPid || !dtdUri || !appUri) throw new Error('MCP launch did not return PID, DTD URI and app URI.');
    await callTool('dtd', {command: 'connect', uri: dtdUri});
    await callTool('dtd', {command: 'listConnectedApps'});
    let loadedTypes = new Set();
    let runtimeFailure;
    const readyDeadline = Date.now() + 30000;
    if (nativeSecurityOnly) {
      const vm = JSON.parse(toolText(await callTool('vm_service', {command: 'callMethod', method: 'getVM', appUri})));
      const isolateId = (vm.isolates?.find(isolate => isolate.name === 'main') || vm.isolates?.[0])?.id;
      if (!isolateId) throw new Error('Native probe has no main isolate.');
      let probe;
      do {
        const isolate = JSON.parse(toolText(await callTool('vm_service', {command: 'callMethod', method: 'getIsolate', isolateId, appUri})));
        if (isolate.extensionRPCs?.includes('ext.cashflow.securityProbe')) {
          probe = JSON.parse(toolText(await callTool('vm_service', {command: 'callMethod', method: 'ext.cashflow.securityProbe', isolateId, appUri})));
          if (probe.complete) break;
        }
        await new Promise(resolve => setTimeout(resolve, 500));
      } while (Date.now() < readyDeadline);
      log.nativeSecuritySummary = probe;
      if (!probe?.complete || !probe.success || !probe.syntheticFixturesRemoved) {
        runtimeFailure = new Error('Native protected-storage probe did not pass and clean up.');
      }
    } else {
      do {
        const tree = await callTool('widget_inspector', {command: 'get_widget_tree', summaryOnly: true, appUri});
        loadedTypes = widgetTypes(JSON.parse(toolText(tree)));
        if (loadedTypes.has('CashflowHome')) break;
        await new Promise(resolve => setTimeout(resolve, 500));
      } while (Date.now() < readyDeadline);
      if (!loadedTypes.has('CashflowHome')) runtimeFailure = new Error('The app did not reach CashflowHome; inspect the startup widget tree.');
    }
    const errors = await callTool('get_runtime_errors', {appUri, clearRuntimeErrors: false});
    if (toolText(errors).trim() !== 'No runtime errors found.') runtimeFailure = new Error('The running app reported errors; inspect the MCP transcript.');
    await callTool('get_app_logs', {pid: launchedPid, maxLines: 100});
    log.runtimeSummary = {loadedHome: loadedTypes.has('CashflowHome'), widgetTypes: [...loadedTypes].sort(), runtimeErrors: toolText(errors).trim() === 'No runtime errors found.' ? 0 : 'reported'};
    // The Windows stop_app implementation kills a batch wrapper and can leave
    // its native app behind. Ask the connected Flutter VM to exit gracefully.
    const vm = JSON.parse(toolText(await callTool('vm_service', {command: 'callMethod', method: 'getVM', appUri})));
    const mainIsolate = vm.isolates?.find(isolate => isolate.name === 'main') || vm.isolates?.[0];
    if (!mainIsolate) throw new Error('The running app has no inspectable main isolate.');
    const isolate = JSON.parse(toolText(await callTool('vm_service', {command: 'callMethod', method: 'getIsolate', isolateId: mainIsolate.id, appUri})));
    if (!isolate.extensionRPCs?.includes('ext.flutter.exit')) throw new Error('The Flutter exit extension is unavailable.');
    try {
      await callTool('vm_service', {command: 'callMethod', method: 'ext.flutter.exit', isolateId: mainIsolate.id, appUri}, 15000);
    } catch (error) {
      // Exiting the VM can close the response socket; completion is checked
      // independently through the server's running-app inventory below.
      log.exitRequestNote = String(error);
    }
    let running;
    for (let attempt = 0; attempt < 20; attempt++) {
      running = await callTool('list_running_apps', {});
      if (!running.structuredContent?.apps?.some(app => app.pid === launchedPid)) break;
      await new Promise(resolve => setTimeout(resolve, 250));
    }
    if (running.structuredContent?.apps?.some(app => app.pid === launchedPid)) throw new Error('MCP app process did not exit.');
    log.runtimeSummary.exited = true;
    launchedPid = undefined;
    try {
      await callTool('dtd', {command: 'disconnect', uri: dtdUri});
    } catch (error) {
      // Flutter closes its owned DTD when it exits. Ignore only that exact
      // already-disconnected condition, after independently confirming exit.
      if (log.runtimeSummary.exited && String(error).includes(`Not connected to DTD at ${dtdUri}`)) {
        log.cleanupNote = 'DTD disconnected automatically when the verified app exit completed.';
      } else {
        throw error;
      }
    }
    if (runtimeFailure) throw runtimeFailure;
  }
  log.success = true;
  console.log(JSON.stringify({server: log.initialize.serverInfo, tools: log.tools.map(tool => tool.name), checks: log.checks.map(check => ({tool: check.tool, durationMs: check.durationMs})), testSummary: log.testSummary, nativeSecuritySummary: log.nativeSecuritySummary, runtimeSummary: log.runtimeSummary && {...log.runtimeSummary, widgetTypes: log.runtimeSummary.widgetTypes.length}, outputPath}, null, 2));
} catch (error) {
  log.success = false;
  log.error = String(error.stack || error);
  process.exitCode = 1;
  console.error(log.error);
} finally {
  if (launchedPid && !childExited) {
    try { await callTool('stop_app', {pid: launchedPid}, 15000); }
    catch (error) { log.cleanupError = String(error); }
  }
  child.stdin.end();
  if (!childExited) {
    await Promise.race([
      new Promise(resolve => child.once('exit', resolve)),
      new Promise(resolve => setTimeout(resolve, 5000)),
    ]);
  }
  if (!childExited) child.kill();
  child.stdout.destroy();
  child.stderr.destroy();
  stdout.close();
  log.finishedAt = new Date().toISOString();
  await mkdir(path.dirname(outputPath), {recursive: true});
  await writeFile(outputPath, `${JSON.stringify(log, null, 2)}\n`);
}
