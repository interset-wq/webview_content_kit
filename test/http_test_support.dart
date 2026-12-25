import 'dart:convert';
import 'dart:io';

class TestResponse {
  TestResponse(this.status, this.headers, this.body);

  final int status;
  final Map<String, List<String>> headers;
  final List<int> body;

  String get text => utf8.decode(body, allowMalformed: true);

  String? header(String name) => headers[name.toLowerCase()]?.join(', ');
}

Future<TestResponse> httpRequest(
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient()..findProxy = ((_) => 'DIRECT');
  try {
    final request = await client.openUrl(method, uri);
    headers.forEach(request.headers.set);
    final response = await request.close();
    final body = await response.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    final captured = <String, List<String>>{};
    response.headers.forEach((name, values) {
      captured[name.toLowerCase()] = List<String>.of(values);
    });
    return TestResponse(response.statusCode, captured, body);
  } finally {
    client.close(force: true);
  }
}
