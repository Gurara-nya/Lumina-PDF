import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumina_pdf/models/translation.dart';
import 'package:lumina_pdf/services/secret_store.dart';
import 'package:lumina_pdf/services/system_proxy.dart';
import 'package:lumina_pdf/services/translation_service.dart';
import 'package:lumina_pdf/state/translation_controller.dart';

/// Answers translation requests by hand.
class FakeTranslator implements Translator {
  final requests = <TranslationRequest>[];
  final streams = <StreamController<String>>[];
  var cancelled = 0;

  @override
  Stream<String> translate(TranslationRequest request, TranslationEndpoint endpoint) {
    requests.add(request);
    final stream = StreamController<String>(onCancel: () => cancelled++);
    streams.add(stream);
    return stream.stream;
  }

  @override
  Future<List<String>> listModels(TranslationEndpoint endpoint) async => ['gpt-5.4-mini'];
}

class MemoryTranslationStore extends TranslationStore {
  MemoryTranslationStore({this.key = ''});

  String key;
  TranslationSettings? settings;
  TranslationLayout? layout;

  @override
  Future<(TranslationSettings, TranslationLayout)> load() async =>
      (settings ?? const TranslationSettings(), layout ?? const TranslationLayout());

  @override
  Future<void> saveSettings(TranslationSettings s) async => settings = s;

  @override
  Future<void> saveLayout(TranslationLayout l) async => layout = l;

  @override
  Future<String?> readKey() async => key;

  @override
  Future<void> writeKey(String k) async => key = k;
}

/// A local stand-in for the Chat Completions API.
class _Server {
  _Server._(this._server);

  final HttpServer _server;
  final requests = <({String path, Map<String, String> headers, Map<String, Object?>? body})>[];
  late Future<void> Function(HttpRequest request, Map<String, Object?>? body) handler;

  static Future<_Server> start() async {
    final server = _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    server._server.listen((request) async {
      final text = await utf8.decoder.bind(request).join();
      final body = text.isEmpty ? null : jsonDecode(text) as Map<String, Object?>;
      final headers = <String, String>{};
      request.headers.forEach((name, values) => headers[name] = values.join(','));
      server.requests.add((path: request.uri.path, headers: headers, body: body));
      await server.handler(request, body);
    });
    return server;
  }

  TranslationEndpoint endpoint({String model = 'gpt-5.4-mini', String key = 'sk-test'}) => TranslationEndpoint(
    baseUrl: 'http://127.0.0.1:${_server.port}/v1',
    apiKey: key,
    model: model,
    proxyMode: TranslationProxyMode.direct,
  );

  Future<void> close() => _server.close(force: true);
}

Future<void> _sse(HttpRequest request, List<String> deltas, {Duration gap = Duration.zero}) async {
  request.response
    ..statusCode = 200
    ..headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8')
    ..bufferOutput = false;
  for (final d in deltas) {
    request.response.write(
      'data: ${jsonEncode({
        'choices': [
          {
            'index': 0,
            'delta': {'content': d},
          },
        ],
      })}\n\n',
    );
    await request.response.flush();
    if (gap > Duration.zero) await Future<void>.delayed(gap);
  }
  request.response.write('data: [DONE]\n\n');
  await request.response.close();
}

Future<void> _json(HttpRequest request, int status, Object body) async {
  request.response
    ..statusCode = status
    ..headers.contentType = body is String ? ContentType.html : ContentType.json
    ..write(body is String ? body : jsonEncode(body));
  await request.response.close();
}

const _hello = TranslationRequest(
  text: 'Hello world',
  target: TranslationLanguage.zhHans,
  secondary: TranslationLanguage.en,
);

void main() {
  group('endpoint', () {
    TranslationEndpoint at(String base) => TranslationEndpoint(baseUrl: base, apiKey: 'k', model: 'm');

    test('accepts the addresses people paste', () {
      expect(
        at('https://api.openai.com/v1').resolve('chat/completions').toString(),
        'https://api.openai.com/v1/chat/completions',
      );
      expect(at('https://api.openai.com/v1/').resolve('models').toString(), 'https://api.openai.com/v1/models');
      expect(
        at('https://api.openai.com').resolve('chat/completions').toString(),
        'https://api.openai.com/v1/chat/completions',
      );
      expect(
        at('api.deepseek.com').resolve('chat/completions').toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(
        at('https://relay.example.com/openai/v1/chat/completions').resolve('chat/completions').toString(),
        'https://relay.example.com/openai/v1/chat/completions',
      );
    });

    test('routes through the chosen proxy', () {
      final uri = Uri.parse('https://api.openai.com/v1/chat/completions');
      expect(
        const TranslationEndpoint(
          baseUrl: '',
          apiKey: '',
          model: '',
          proxyMode: TranslationProxyMode.custom,
          proxy: 'http://127.0.0.1:7890/',
        ).proxyDirective(uri),
        'PROXY 127.0.0.1:7890',
      );
      expect(
        const TranslationEndpoint(
          baseUrl: '',
          apiKey: '',
          model: '',
          proxyMode: TranslationProxyMode.direct,
        ).proxyDirective(uri),
        'DIRECT',
      );
      expect(
        SystemProxy.directiveFor(uri, environment: {'https_proxy': 'http://10.0.0.2:3128'}),
        'PROXY 10.0.0.2:3128',
      );
    });

    test('asks this machine for its proxy without failing', () {
      // Whatever the machine is set to: the registry read must not throw.
      final api = Uri.parse('https://api.openai.com/v1/chat/completions');
      expect(() => SystemProxy.describe(), returnsNormally);
      final directive = SystemProxy.directiveFor(api, environment: const {});
      expect(directive == 'DIRECT' || directive.startsWith('PROXY '), isTrue, reason: directive);
      expect(SystemProxy.directiveFor(Uri.parse('http://127.0.0.1:9/v1'), environment: const {}), 'DIRECT');
    });

    test('reads the Windows proxy settings', () {
      final api = Uri.parse('https://api.openai.com/v1');
      expect(SystemProxy.windowsDirective(api, server: '127.0.0.1:7890'), 'PROXY 127.0.0.1:7890; DIRECT');
      expect(
        SystemProxy.windowsDirective(api, server: 'http=127.0.0.1:7890;https=127.0.0.1:7891;socks=127.0.0.1:7892'),
        'PROXY 127.0.0.1:7891; DIRECT',
      );
      expect(
        SystemProxy.windowsDirective(api, server: 'socks=127.0.0.1:7892'),
        'DIRECT',
        reason: 'SOCKS cannot carry HTTPS here',
      );
      expect(
        SystemProxy.windowsDirective(Uri.parse('http://intranet/v1'), server: '127.0.0.1:7890', bypass: '<local>'),
        'DIRECT',
      );
      expect(
        SystemProxy.windowsDirective(
          Uri.parse('https://llm.corp.example/v1'),
          server: '127.0.0.1:7890',
          bypass: '*.corp.example;<local>',
        ),
        'DIRECT',
      );
      expect(SystemProxy.windowsDirective(Uri.parse('http://127.0.0.1:8080/v1'), server: '127.0.0.1:7890'), 'DIRECT');
    });
  });

  group('stream parser', () {
    test('collects deltas, joins split JSON, stops at DONE and surfaces errors', () {
      final p = SseTranslationParser();
      expect(p.add(': keep-alive'), isNull);
      expect(p.add('data: {"choices":[{"delta":{"role":"assistant"}}]}'), isNull);
      expect(p.add('data: {"choices":[{"delta":{"content":"你好"}}]}'), '你好');
      expect(p.add(''), isNull);
      expect(p.add('data:{"choices":[{"delta":'), isNull, reason: 'one object over two data lines');
      expect(p.add('data:{"content":"，世界"}}]}'), '，世界');
      expect(p.add('data: [DONE]'), isNull);
      expect(p.done, isTrue);

      final failing = SseTranslationParser();
      expect(
        () => failing.add('data: {"error":{"message":"overloaded"}}'),
        throwsA(isA<TranslationException>().having((e) => e.detail, 'detail', 'overloaded')),
      );
    });
  });

  group('OpenAI translator', () {
    late _Server server;
    setUp(() async => server = await _Server.start());
    tearDown(() => server.close());

    test('streams the translation and asks for no reasoning on new models', () async {
      server.handler = (request, body) => _sse(request, ['你好', '，', '世界']);
      final out = await OpenAiTranslator().translate(_hello, server.endpoint()).toList();
      expect(out.join(), '你好，世界');
      final sent = server.requests.single;
      expect(sent.path, '/v1/chat/completions');
      expect(sent.headers['authorization'], 'Bearer sk-test');
      expect(sent.body!['model'], 'gpt-5.4-mini');
      expect(sent.body!['stream'], isTrue);
      expect(sent.body!['reasoning_effort'], 'none');
      final messages = (sent.body!['messages'] as List).cast<Map>();
      expect(messages.last['content'], 'Hello world');
      expect(messages.first['content'], contains('Simplified Chinese'));
      expect(messages.first['content'], contains('English instead'), reason: 'text already in Chinese goes to English');
    });

    test('repeats the request without the reasoning option when a service rejects it', () async {
      server.handler = (request, body) async {
        if (body!.containsKey('reasoning_effort')) {
          return _json(request, 400, {
            'error': {
              'message': "Unrecognized request argument supplied: reasoning_effort",
              'type': 'invalid_request_error',
            },
          });
        }
        return _sse(request, ['ok']);
      };
      final out = await OpenAiTranslator().translate(_hello, server.endpoint(model: 'gpt-5.2')).join();
      expect(out, 'ok');
      expect(server.requests, hasLength(2));
      expect(server.requests.last.body!.containsKey('reasoning_effort'), isFalse);
    });

    test('older and other models get no reasoning option', () {
      expect(OpenAiTranslator.skipsReasoning('gpt-5.4-mini'), isTrue);
      expect(OpenAiTranslator.skipsReasoning('gpt-6-luna'), isTrue);
      expect(OpenAiTranslator.skipsReasoning('gpt-4o-mini'), isFalse);
      expect(OpenAiTranslator.skipsReasoning('deepseek-chat'), isFalse);
    });

    test('accepts a service that answers in one piece', () async {
      server.handler = (request, body) => _json(request, 200, {
        'choices': [
          {
            'message': {'role': 'assistant', 'content': '整段译文'},
          },
        ],
      });
      expect(await OpenAiTranslator().translate(_hello, server.endpoint(model: 'deepseek-chat')).join(), '整段译文');
    });

    test('explains failures in terms of what to fix', () async {
      Future<TranslationException> failure(int status, Object body, {String model = 'gpt-5.4-mini'}) async {
        server.handler = (request, _) => _json(request, status, body);
        try {
          await OpenAiTranslator().translate(_hello, server.endpoint(model: model)).join();
        } on TranslationException catch (e) {
          return e;
        }
        fail('no error');
      }

      final auth = await failure(401, {
        'error': {'message': 'Incorrect API key provided: sk-test.', 'code': 'invalid_api_key'},
      });
      expect(auth.kind, TranslationFailure.auth);
      expect(auth.detail, contains('Incorrect API key'));
      expect(auth.settingsFix, isTrue);

      final model = await failure(404, {
        'error': {
          'message': 'The model `gpt-x` does not exist or you do not have access to it.',
          'code': 'model_not_found',
        },
      }, model: 'gpt-x');
      expect(model.kind, TranslationFailure.model);
      expect(model.message, contains('gpt-x'));

      final region = await failure(403, {
        'error': {
          'message': 'Country, region, or territory not supported',
          'code': 'unsupported_country_region_territory',
        },
      });
      expect(region.kind, TranslationFailure.region);

      final quota = await failure(429, {
        'error': {
          'message': 'You exceeded your current quota, please check your plan and billing details.',
          'code': 'insufficient_quota',
        },
      });
      expect(quota.kind, TranslationFailure.quota);

      final busy = await failure(503, '<html><body>Service Unavailable</body></html>');
      expect(busy.kind, TranslationFailure.server);
      expect(busy.detail, 'Service Unavailable');
    });

    test('reports an unreachable service as a network problem', () async {
      final port = server._server.port;
      await server.close();
      final endpoint = TranslationEndpoint(
        baseUrl: 'http://127.0.0.1:$port/v1',
        apiKey: 'k',
        model: 'm',
        proxyMode: TranslationProxyMode.direct,
      );
      await expectLater(
        OpenAiTranslator().translate(_hello, endpoint).join(),
        throwsA(isA<TranslationException>().having((e) => e.kind, 'kind', TranslationFailure.network)),
      );
    });

    test('cancelling abandons the request', () async {
      final finished = Completer<void>();
      server.handler = (request, body) async {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType('text', 'event-stream')
          ..bufferOutput = false;
        try {
          for (var i = 0; i < 200; i++) {
            request.response.write('data: {"choices":[{"delta":{"content":"$i "}}]}\n\n');
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        } catch (_) {
          // The client hung up.
        }
        finished.complete();
      };
      final got = <String>[];
      late StreamSubscription<String> sub;
      final first = Completer<void>();
      sub = OpenAiTranslator().translate(_hello, server.endpoint()).listen((d) {
        got.add(d);
        if (!first.isCompleted) first.complete();
      });
      await first.future;
      await sub.cancel();
      await finished.future.timeout(const Duration(seconds: 5));
      expect(got.length, lessThan(200));
    });

    test('lists chat models, small ones first', () async {
      server.handler = (request, body) => _json(request, 200, {
        'data': [
          {'id': 'text-embedding-3-small'},
          {'id': 'gpt-5.4'},
          {'id': 'gpt-5.4-mini'},
          {'id': 'whisper-1'},
          {'id': 'gpt-6-luna'},
        ],
      });
      final models = await OpenAiTranslator().listModels(server.endpoint());
      expect(models, ['gpt-6-luna', 'gpt-5.4-mini', 'gpt-5.4']);
      expect(server.requests.single.path, '/v1/models');
    });
  });

  group('languages and passages', () {
    test('knows when a passage is already in the target language', () {
      const s = TranslationSettings();
      expect(s.targetFor('The quick brown fox'), TranslationLanguage.zhHans);
      expect(s.targetFor('液态玻璃的折射效果'), TranslationLanguage.en);
      expect(TranslationLanguage.ja.writes('これは日本語の文章です'), isTrue);
      expect(TranslationLanguage.zhHans.writes('これは日本語の文章です'), isFalse);
      expect(TranslationLanguage.ko.writes('한국어 문장'), isTrue);
    });

    test('words and terms are answered like a dictionary', () {
      bool term(String t) =>
          TranslationRequest(text: t, target: TranslationLanguage.zhHans, secondary: TranslationLanguage.en).isTerm;
      expect(term('refraction'), isTrue);
      expect(term('liquid glass'), isTrue);
      expect(term('The glass bends the light behind it.'), isFalse);
      expect(term('折射'), isTrue);
      expect(term('液态玻璃会弯折它背后的光线'), isFalse);
      expect(
        TranslationPrompt.system(
          const TranslationRequest(
            text: 'refraction',
            target: TranslationLanguage.zhHans,
            secondary: TranslationLanguage.en,
          ),
        ),
        contains('dictionary'),
      );
    });

    test('PDF line breaks become prose', () {
      expect(
        TranslationController.normalize('The liquid glass re-\nfracts the light\nbehind it.'),
        'The liquid glass refracts the light behind it.',
      );
      expect(TranslationController.normalize('液态玻璃会\n弯折背后的光线。'), '液态玻璃会弯折背后的光线。');
      expect(
        TranslationController.normalize('First paragraph\nends here.\n\nSecond one.'),
        'First paragraph ends here.\n\nSecond one.',
      );
      expect(TranslationController.normalize('  spaced \t  out\r\nwords  '), 'spaced out words');
    });
  });

  group('controller', () {
    late FakeTranslator translator;
    late MemoryTranslationStore store;
    late TranslationController c;

    setUp(() async {
      translator = FakeTranslator();
      store = MemoryTranslationStore(key: 'sk-test');
      c = TranslationController(store: store, translator: translator);
      await c.load();
    });
    tearDown(() => c.dispose());

    test('streams a translation, then answers the same passage from memory', () async {
      final phases = <TranslationPhase>[];
      c.job.addListener(() => phases.add(c.job.value.phase));
      c.translate('Hello\nworld');
      expect(c.job.value.source, 'Hello world');
      expect(c.job.value.phase, TranslationPhase.waiting);
      translator.streams.single
        ..add('你好，')
        ..add('世界');
      await Future<void>.delayed(Duration.zero);
      expect(c.job.value.phase, TranslationPhase.streaming);
      expect(c.job.value.result, '你好，世界');
      await translator.streams.single.close();
      await Future<void>.delayed(Duration.zero);
      expect(c.job.value.phase, TranslationPhase.done);

      c.translate('Hello world');
      expect(translator.requests, hasLength(1), reason: 'the passage on show is not asked for again');
      final ended = translator.cancelled;
      c.translate('Something else');
      c.translate('Hello world');
      expect(translator.requests, hasLength(2), reason: 'the first passage comes from memory');
      expect(c.job.value.fromCache, isTrue);
      expect(c.job.value.result, '你好，世界');
      expect(translator.cancelled, ended + 1, reason: 'the passage in between was abandoned');
    });

    test('a new selection abandons the translation under way', () async {
      c.translate('One');
      translator.streams.first.add('一');
      await Future<void>.delayed(Duration.zero);
      c.translate('Two');
      expect(translator.cancelled, 1);
      translator.streams.first.add('stale');
      await Future<void>.delayed(Duration.zero);
      expect(c.job.value.source, 'Two');
      expect(c.job.value.result, isEmpty);
    });

    test('failures keep the passage so it can be retried', () async {
      c.translate('Hello');
      translator.streams.single.addError(
        const TranslationException(TranslationFailure.auth, 'API Key 无效或已失效', detail: 'Incorrect API key'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.job.value.phase, TranslationPhase.failed);
      expect(c.job.value.error, 'API Key 无效或已失效');
      expect(c.job.value.errorDetail, 'Incorrect API key');
      c.retry();
      expect(translator.requests, hasLength(2));
      expect(c.job.value.phase, TranslationPhase.waiting);
    });

    test('without a key it asks for one, and a new key retries', () async {
      await c.setApiKey('');
      c.translate('Hello');
      expect(translator.requests, isEmpty);
      expect(c.job.value.phase, TranslationPhase.failed);
      expect(c.hasKey, isFalse);
      await c.setApiKey('  sk-new  ');
      expect(store.key, 'sk-new');
      expect(c.maskedKey, '••••••', reason: 'short keys are hidden entirely');
      expect(translator.requests, hasLength(1));
    });

    test('long selections are cut and flagged', () {
      c.translate('word ' * 2000);
      expect(c.job.value.truncated, isTrue);
      expect(translator.requests.single.text.length, TranslationController.maxChars);
    });

    test('layout changes are saved, docking pins the window', () async {
      c.dockTo(TranslationDock.right);
      expect(c.layout.value.dock, TranslationDock.right);
      expect(c.layout.value.stays, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(store.layout?.dock, TranslationDock.right);
      c.updateLayout((l) => l.copyWith(dock: TranslationDock.floating, pinned: false));
      expect(c.layout.value.stays, isFalse);
    });

    test('changing the model forgets cached translations', () async {
      c.translate('Hello');
      translator.streams.single.add('你好');
      await translator.streams.single.close();
      await Future<void>.delayed(Duration.zero);
      await c.updateSettings((s) => s.copyWith(model: 'gpt-6-luna'));
      c.translate('Other');
      c.translate('Hello');
      expect(translator.requests, hasLength(3));
    });
  });

  group('glossary and requirements', () {
    test('terms are found as whole words, plurals included; Chinese anywhere', () {
      const shader = GlossaryEntry('shader', '着色器');
      expect(shader.appearsIn('Each Shader runs per pixel.'), isTrue);
      expect(shader.appearsIn('The shaders are compiled once.'), isTrue);
      expect(shader.appearsIn('shadermap textures'), isFalse, reason: 'not inside another word');
      const term = GlossaryEntry('ray tracing', '光线追踪');
      expect(term.appearsIn('Real-time Ray Tracing is costly.'), isTrue);
      const zh = GlossaryEntry('液态玻璃', 'liquid glass');
      expect(zh.appearsIn('这是液态玻璃效果'), isTrue);
      expect(const GlossaryEntry(' ', 'x').isValid, isFalse);
    });

    test('lines of terms are read with any usual separator', () {
      final entries = GlossaryEntry.parseLines(
        'refraction = 折射\nshader -> 着色器\nmesh → 网格\n# a comment\nbias: 偏置\nkernel\t核函数\n\nbroken line\n = no term',
      );
      expect(entries.map((e) => '${e.term}|${e.translation}'), [
        'refraction|折射',
        'shader|着色器',
        'mesh|网格',
        'bias|偏置',
        'kernel|核函数',
      ]);
      expect(GlossaryEntry.parseLines(GlossaryEntry.toLines(entries)), entries);
    });

    test('the prompt carries the requirements and the terms the passage mentions', () {
      const r = TranslationRequest(
        text: 'Shaders bend light.',
        target: TranslationLanguage.zhHans,
        secondary: TranslationLanguage.en,
        instructions: '使用严谨的学术书面语。',
        terms: [GlossaryEntry('shader', '着色器')],
      );
      final prompt = TranslationPrompt.system(r);
      expect(prompt, contains('使用严谨的学术书面语。'));
      expect(prompt, contains('- shader → 着色器'));
      expect(TranslationPrompt.system(_hello), isNot(contains('requirements')));
    });

    test('only mentioned terms are sent, and changing them asks again', () async {
      final translator = FakeTranslator();
      final c = TranslationController(
        store: MemoryTranslationStore(key: 'sk-test'),
        translator: translator,
      );
      addTearDown(c.dispose);
      await c.load();
      await c.updateSettings(
        (s) => s.copyWith(
          instructions: '术语附原文。',
          glossary: const [GlossaryEntry('shader', '着色器'), GlossaryEntry('mesh', '网格')],
        ),
      );
      c.translate('Every shader samples the texture.');
      final sent = translator.requests.single;
      expect(sent.terms, const [GlossaryEntry('shader', '着色器')]);
      expect(sent.instructions, '术语附原文。');
      expect(c.job.value.terms, sent.terms);
      translator.streams.single.add('每个着色器都会采样纹理。');
      await translator.streams.single.close();
      await Future<void>.delayed(Duration.zero);

      c.translate('Every shader samples the texture.');
      expect(translator.requests, hasLength(1), reason: 'unchanged: nothing new to ask');
      await c.addTerm(const GlossaryEntry('Texture', '贴图'));
      c.translate('Every shader samples the texture.');
      expect(translator.requests, hasLength(2), reason: 'a new term for the passage asks again');
      expect(translator.requests.last.terms.map((e) => e.translation), ['着色器', '贴图']);
      await c.addTerm(const GlossaryEntry('texture', '纹理'));
      expect(c.settings.glossary.where((e) => e.term.toLowerCase() == 'texture').single.translation, '纹理');
    });

    test('requirements and glossary are kept between sessions', () async {
      SharedPreferences.setMockInitialValues({});
      final store = TranslationStore(secrets: SecretStore(directory: () async => Directory.systemTemp));
      const saved = TranslationSettings(
        instructions: '保留格式。',
        glossary: [GlossaryEntry('refraction', '折射'), GlossaryEntry('液态玻璃', 'liquid glass')],
      );
      await store.saveSettings(saved);
      final (loaded, _) = await store.load();
      expect(loaded.instructions, '保留格式。');
      expect(loaded.glossary, saved.glossary);
      expect(loaded, saved);
    });
  });

  test('the key is sealed on disk and can be forgotten', () async {
    final dir = await Directory.systemTemp.createTemp('lumina_secret');
    addTearDown(() => dir.delete(recursive: true));
    final store = SecretStore(directory: () async => dir);
    expect(await store.read('k'), isNull);
    await store.write('k', 'sk-proj-1234567890');
    final raw = await File('${dir.path}${Platform.pathSeparator}k.secret').readAsString();
    expect(raw, isNot(contains('1234567890')));
    if (Platform.isWindows) expect(raw, startsWith('dpapi:'));
    expect(await store.read('k'), 'sk-proj-1234567890');
    await store.write('k', '');
    expect(await store.read('k'), isNull);
  });
}
