import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:stream_channel/stream_channel.dart';

/// Framing format for stdio JSON-RPC communication.
enum RpcFraming {
  /// Standard LSP `Content-Length: <bytes>\r\n\r\n<utf8-json>` framing.
  lsp,

  /// Newline-delimited JSON-RPC (`<json>\n`), matching MCP and CLI tooling.
  line,
}

/// Creates a [StreamChannel<String>] over byte [input]/[output] streams using
/// newline-delimited JSON-RPC framing.
StreamChannel<String> lineFramedChannel({
  required Stream<List<int>> input,
  required StreamSink<List<int>> output,
}) => StreamChannel.withCloseGuarantee(input, output)
    .transform(StreamChannelTransformer.fromCodec(utf8))
    .transformStream(const LineSplitter())
    .transformSink(
      StreamSinkTransformer.fromHandlers(
        handleData: (data, sink) {
          sink.add('$data\n');
        },
      ),
    );

/// Creates a [StreamChannel<String>] over byte [input]/[output] streams using
/// standard LSP `Content-Length` byte-length headers.
StreamChannel<String> lspFramedChannel({
  required Stream<List<int>> input,
  required StreamSink<List<int>> output,
}) {
  final incoming = StreamController<String>();
  final buffer = BytesBuilder(copy: false);
  int? expectedLength;

  void drain() {
    while (true) {
      if (expectedLength != null) {
        // Fast-path: avoid copying buffered body bytes until the full frame
        // has arrived (keeps large payload reassembly O(N) instead of O(N²)).
        if (buffer.length < expectedLength!) return;
        final bytes = buffer.takeBytes();
        final bodyBytes = bytes.sublist(0, expectedLength!);
        final remaining = bytes.sublist(expectedLength!);
        expectedLength = null;
        if (remaining.isNotEmpty) {
          buffer.add(remaining);
        }
        try {
          incoming.add(utf8.decode(bodyBytes));
        } on FormatException catch (e, s) {
          incoming.addError(e, s);
        }
      } else {
        if (buffer.length < 4) return;
        final bytes = buffer.takeBytes();
        final headerEnd = _indexOfHeaderEnd(bytes);
        if (headerEnd < 0) {
          buffer.add(bytes);
          return;
        }
        final headerText = ascii.decode(
          bytes.sublist(0, headerEnd),
          allowInvalid: true,
        );
        final length = _parseContentLength(headerText);
        final remaining = bytes.sublist(headerEnd + 4);
        if (remaining.isNotEmpty) {
          buffer.add(remaining);
        }
        if (length == null || length < 0) {
          incoming.addError(
            const FormatException('Missing or invalid Content-Length header.'),
          );
          continue;
        }
        expectedLength = length;
      }
    }
  }

  final sub = input.listen(
    (chunk) {
      buffer.add(chunk);
      drain();
    },
    onError: incoming.addError,
    onDone: incoming.close,
  );
  incoming.onCancel = sub.cancel;

  final framedSink = StreamSinkTransformer<String, List<int>>.fromHandlers(
    handleData: (message, sink) {
      final payload = utf8.encode(message);
      final header = ascii.encode('Content-Length: ${payload.length}\r\n\r\n');
      sink.add(header);
      sink.add(payload);
    },
  ).bind(output);

  return StreamChannel<String>(incoming.stream, framedSink);
}

/// Wraps a byte [output] sink (such as `stdout`) so broken-pipe errors during
/// writes, flushes, or close never crash the server with an unhandled
/// exception.
///
/// When [onFlush] is provided (for example `stdout.flush`), it is awaited on
/// [StreamSink.close] so buffered responses are written before process exit.
StreamSink<List<int>> safeByteSink(
  StreamSink<List<int>> output, {
  Future<void> Function()? onFlush,
  bool closeInner = false,
}) => _SafeByteSink(output, onFlush, closeInner);

final class _SafeByteSink implements StreamSink<List<int>> {
  _SafeByteSink(this._inner, this._onFlush, this._closeInner) {
    // Prevent unhandled async errors from `IOSink.done` if the peer closes
    // the pipe abruptly while bytes are in flight.
    unawaited(_inner.done.catchError((Object _) {}));
  }

  final StreamSink<List<int>> _inner;
  final Future<void> Function()? _onFlush;
  final bool _closeInner;
  final Completer<void> _done = Completer<void>();
  bool _closed = false;
  bool _broken = false;

  @override
  void add(List<int> event) {
    if (_closed || _broken) return;
    try {
      _inner.add(event);
    } catch (_) {
      _broken = true;
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (_closed || _broken) return;
    try {
      _inner.addError(error, stackTrace);
    } catch (_) {
      _broken = true;
    }
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    if (_closed || _broken) return;
    await for (final chunk in stream) {
      if (_closed || _broken) break;
      add(chunk);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return _done.future;
    _closed = true;
    if (!_broken) {
      try {
        await _onFlush?.call();
      } catch (_) {
        _broken = true;
      }
      if (!_broken && _closeInner) {
        try {
          await _inner.close();
        } catch (_) {
          _broken = true;
        }
      }
    }
    if (!_done.isCompleted) {
      _done.complete();
    }
    return _done.future;
  }

  @override
  Future<void> get done => _done.future;
}

int _indexOfHeaderEnd(Uint8List bytes) {
  for (var i = 0; i <= bytes.length - 4; i++) {
    if (bytes[i] == 0x0D &&
        bytes[i + 1] == 0x0A &&
        bytes[i + 2] == 0x0D &&
        bytes[i + 3] == 0x0A) {
      return i;
    }
  }
  return -1;
}

int? _parseContentLength(String header) {
  for (final line in header.split('\r\n')) {
    final idx = line.indexOf(':');
    if (idx < 0) continue;
    final key = line.substring(0, idx).trim().toLowerCase();
    if (key == 'content-length') {
      return int.tryParse(line.substring(idx + 1).trim());
    }
  }
  return null;
}
