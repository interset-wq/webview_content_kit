import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

void main() {
  group('encodeJsLiteral', () {
    test('escapes HTML-sensitive characters and line separators', () {
      final encoded = encodeJsLiteral({
        'html': '</script><script>alert("x")</script>',
        'amp': 'a & b',
        'line': 'a\u2028b\u2029c',
      });
      expect(encoded, isNot(contains('<')));
      expect(encoded, isNot(contains('>')));
      expect(encoded, isNot(contains('&')));
      expect(encoded, isNot(contains('\u2028')));
      expect(encoded, isNot(contains('\u2029')));
      expect(encoded, contains(r'\u003c/script\u003e'));
      expect(encoded, contains(r'\u0026'));
    });

    test('round-trips normal JSON values', () {
      expect(encodeJsLiteral('hello'), '"hello"');
      expect(encodeJsLiteral(42), '42');
      expect(encodeJsLiteral(null), 'null');
      expect(encodeJsLiteral([1, true]), '[1,true]');
    });
  });

  group('path validation', () {
    test('accepts normalized relative paths', () {
      expect(splitContentPath('index.html'), ['index.html']);
      expect(splitContentPath('notes/a b.md'), ['notes', 'a b.md']);
      expect(isValidPathSegment('..hidden'), isTrue);
    });

    test('rejects traversal and malformed segments', () {
      expect(splitContentPath(''), isNull);
      expect(splitContentPath('/abs'), isNull);
      expect(splitContentPath('dir/'), isNull);
      expect(splitContentPath('a//b'), isNull);
      expect(splitContentPath('a/../b'), isNull);
      expect(splitContentPath('./a'), isNull);
      expect(splitContentPath(r'a\b'), isNull);
      expect(isValidPathSegment('a/b'), isFalse);
      expect(isValidPathSegment('a\x00b'), isFalse);
    });
  });

  group('ConfigScript', () {
    test('renders multiple globals with escaped JSON', () {
      final script = ConfigScript(
        path: 'ui.js',
        globals: {
          '__PULLREAD_LANG__': 'zh',
          '__PULLREAD_UI__': {'close': '</script> & "quoted"'},
        },
      );
      final output = script.render();
      expect(output, contains('window["__PULLREAD_LANG__"] = "zh";'));
      expect(output, contains('window["__PULLREAD_UI__"] = '));
      expect(output, contains(r'\u003c/script\u003e'));
      expect(output, isNot(contains('</script>')));
      expect(output.trim().split('\n').length, 2);
    });

    test('validates paths and global names', () {
      expect(
        () => ConfigScript(path: '../ui.js', globals: const {}),
        throwsArgumentError,
      );
      expect(
        () => ConfigScript(path: 'ui.js', globals: {'': 1}),
        throwsArgumentError,
      );
    });
  });

  group('ContentSecurityPolicy', () {
    test('renders directives in insertion order', () {
      final csp = ContentSecurityPolicy.offlineDefault();
      final header = csp.headerValue;
      expect(header, startsWith("default-src 'self'; script-src 'self';"));
      expect(header, contains("frame-src 'none'"));
      expect(header, contains("media-src 'self' http: https:"));
      expect(
        ContentSecurityPolicy.offlineDefault(
          allowRemoteMedia: false,
        ).headerValue,
        contains("media-src 'self'"),
      );
    });
  });

  group('transport script', () {
    test('builds an injection-safe receive snippet', () {
      final script = buildReceiveScript(
        '{"text":"a \\" b / </script>"}',
        receiveName: '__receive"x',
      );
      expect(script, contains(r'window["__receive\"x"]'));
      expect(script, isNot(contains('</script>')));
      expect(script, contains(r'\u003c/script\u003e'));
      expect(
        script,
        startsWith(r'if (typeof window["__receive\"x"] === "function")'),
      );
    });
  });
}
