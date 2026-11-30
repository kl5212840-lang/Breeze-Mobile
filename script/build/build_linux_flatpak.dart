#!/usr/bin/env dart

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

const String _green = '\x1B[32m';
const String _cyan = '\x1B[36m';
const String _yellow = '\x1B[33m';
const String _red = '\x1B[31m';
const String _reset = '\x1B[0m';

void _log(String message, {String color = _cyan}) {
  print('$color$message$_reset');
}

Never _fail(String message, {int code = 1}) {
  _log(message, color: _red);
  exit(code);
}

Future<void> _run(
  String executable,
  List<String> arguments, {
  required String cwd,
  Map<String, String>? environment,
}) async {
  _log('> $executable ${arguments.join(' ')}');
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: cwd,
    environment: environment,
    runInShell: true,
  );

  process.stdout.transform(utf8.decoder).listen(stdout.write);
  process.stderr.transform(utf8.decoder).listen(stderr.write);
  final exitCode = await process.exitCode;
  if (exitCode != 0) {
    _fail(
      'Command failed with exit code $exitCode: $executable ${arguments.join(' ')}',
    );
  }
}

Future<void> _buildLinuxRelease(String projectRoot) async {
  final env = Map<String, String>.from(Platform.environment);
  final sentryDsn = env['SENTRY_DSN']?.trim() ?? '';
  final symbolsDir = env['SPLIT_DEBUG_INFO']?.trim() ?? 'build/symbols';

  final args = <String>[
    'build',
    'linux',
    '--release',
    '--split-debug-info=$symbolsDir',
  ];
  if (sentryDsn.isNotEmpty) {
    args.add('--dart-define=sentry_dsn=$sentryDsn');
    _log('Detected SENTRY_DSN, injecting dart-define.', color: _green);
  } else {
    _log('SENTRY_DSN not set, continue without dart-define.', color: _yellow);
  }

  await _run('flutter', args, cwd: projectRoot);

  // sentry_flutter 10 默认切到 breakpad 后不再产出 crashpad_handler，
  // 该文件仅在使用 crashpad 后端时存在，缺失属于正常情况。
  final crashpad = File(
    '$projectRoot${Platform.pathSeparator}build${Platform.pathSeparator}linux${Platform.pathSeparator}x64${Platform.pathSeparator}release${Platform.pathSeparator}bundle${Platform.pathSeparator}lib${Platform.pathSeparator}crashpad_handler',
  );
  if (await crashpad.exists()) {
    await _run('chmod', ['+x', crashpad.path], cwd: projectRoot);
  } else {
    _log(
      'crashpad_handler not bundled (non-crashpad backend?), skip chmod.',
      color: _yellow,
    );
  }
}

Future<void> _uploadSentrySymbolsIfConfigured(String projectRoot) async {
  final env = Platform.environment;
  final token = env['SENTRY_AUTH_TOKEN']?.trim() ?? '';
  final org = env['SENTRY_ORG']?.trim() ?? '';
  final project = env['SENTRY_PROJECT']?.trim() ?? '';

  if (token.isEmpty || org.isEmpty || project.isEmpty) {
    _log(
      'SENTRY_AUTH_TOKEN/SENTRY_ORG/SENTRY_PROJECT missing, skip symbol upload.',
      color: _yellow,
    );
    return;
  }

  _log('Uploading Linux symbols to Sentry...', color: _green);
  await _run('fvm', [
    'dart',
    'run',
    'sentry_dart_plugin',
    '--sentry-define=auth_token=$token',
  ], cwd: projectRoot);
}

const _defaultManifest = 'flatpak/io.github.windy.breeze.yml';

typedef _ManifestInfo = (
  String path,
  String appId,
  String runtime,
  String sdk,
  String version,
);

Future<_ManifestInfo> _readManifest(String projectRoot) async {
  final configured = Platform.environment['MANIFEST']?.trim() ?? '';
  final path = configured.isEmpty ? _defaultManifest : configured;
  final file = File(path.startsWith('/') ? path : '$projectRoot/$path');
  final contents = await file.readAsString();

  String valueFor(String key) {
    final match = RegExp(
      "^$key:[ \\t]*[\"']?([a-zA-Z0-9_.-]+)[\"']?[ \\t]*(?:#.*)?\$",
      multiLine: true,
    ).firstMatch(contents);
    if (match == null) throw FormatException('Missing $key in ${file.path}');
    return match.group(1)!;
  }

  return (
    file.path,
    valueFor('app-id'),
    valueFor('runtime'),
    valueFor('sdk'),
    valueFor('runtime-version'),
  );
}

Future<void> _buildFlatpak(String projectRoot, _ManifestInfo manifest) async {
  final (manifestPath, appId, _, _, _) = manifest;
  final env = Platform.environment;
  final buildDir = env['BUILD_DIR']?.trim().isNotEmpty == true
      ? env['BUILD_DIR']!.trim()
      : 'build-flatpak';
  final repoDir = env['REPO_DIR']?.trim().isNotEmpty == true
      ? env['REPO_DIR']!.trim()
      : 'repo-flatpak';
  final bundleName = env['BUNDLE_NAME']?.trim().isNotEmpty == true
      ? env['BUNDLE_NAME']!.trim()
      : 'breeze.flatpak';

  final useUserInstall = (env['FLATPAK_BUILDER_USER']?.trim() ?? '1') == '1';
  final installDepsFrom =
      env['FLATPAK_INSTALL_DEPS_FROM']?.trim().isNotEmpty == true
      ? env['FLATPAK_INSTALL_DEPS_FROM']!.trim()
      : 'flathub';

  await Directory(
    '$projectRoot${Platform.pathSeparator}$buildDir',
  ).create(recursive: true);
  await Directory(
    '$projectRoot${Platform.pathSeparator}$repoDir',
  ).create(recursive: true);

  final args = <String>[
    '--force-clean',
    '--repo=$repoDir',
    if (useUserInstall) '--user',
    if (installDepsFrom.isNotEmpty) '--install-deps-from=$installDepsFrom',
    buildDir,
    manifestPath,
  ];

  await _run('flatpak-builder', args, cwd: projectRoot);
  await _run('flatpak', [
    'build-bundle',
    repoDir,
    bundleName,
    appId,
  ], cwd: projectRoot);
}

Future<void> main(List<String> args) async {
  if (args.contains('--help')) {
    print(
      'Usage: dart script/build/build_linux_flatpak.dart '
      '[--check-manifest | --package-only] [--local-only]',
    );
    return;
  }

  final projectRoot = File.fromUri(Platform.script).parent.parent.parent.path;
  final manifest = await _readManifest(projectRoot);
  final (_, appId, runtime, sdk, version) = manifest;
  _log('Flatpak ID: $appId');
  _log('Runtime: $runtime//$version · SDK: $sdk//$version');
  if (args.contains('--check-manifest')) return;
  if (!Platform.isLinux) {
    _fail('Packaging the Flutter Linux application requires Linux.');
  }

  _log('=== Breeze Linux Build Pipeline ===', color: _green);
  _log('Project root: $projectRoot', color: _green);

  if (!args.contains('--package-only')) {
    await _buildLinuxRelease(projectRoot);
    if (!args.contains('--local-only')) {
      await _uploadSentrySymbolsIfConfigured(projectRoot);
    }
  }
  await _buildFlatpak(projectRoot, manifest);
  _log('Flatpak bundle prepared locally.', color: _green);
}
