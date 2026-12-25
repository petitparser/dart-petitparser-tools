import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:petitparser_tools/src/server/rpc_framing.dart';
import 'package:test/test.dart';

void main() {
  group('lineFramedChannel', () {
    test(
      'round-trips multi-line UTF-8 messages across chunk boundaries',
      () async {
        final incoming = StreamController<List<int>>();
        final outgoing = StreamController<List<int>>();
        final collected = <int>[];
        final outSub = outgoing.stream.listen(collected.addAll);

        final channel = lineFramedChannel(
          input: incoming.stream,
          output: outgoing.sink,
        );

        final received = <String>[];
        final inDone = channel.stream.listen(received.add).asFuture<void>();

        final msg1 = utf8.encode('{"msg":"héllo"}\n');
        incoming.add(msg1.sublist(0, 10));
        incoming.add(msg1.sublist(10));
        incoming.add(utf8.encode('{"msg":"world"}\n'));
        await incoming.close();
        await inDone;

        check(received).deepEquals(['{"msg":"héllo"}', '{"msg":"world"}']);

        channel.sink.add('{"reply":1}');
        channel.sink.add('{"reply":2}');
        await channel.sink.close();
        await outSub.cancel();

        check(utf8.decode(collected)).equals('{"reply":1}\n{"reply":2}\n');
      },
    );
  });

  group('lspFramedChannel', () {
    test(
      'handles chunked headers, multi-byte UTF-8, and back-to-back frames',
      () async {
        final incoming = StreamController<List<int>>();
        final outgoing = StreamController<List<int>>();
        final collected = <int>[];
        final outSub = outgoing.stream.listen(collected.addAll);

        final channel = lspFramedChannel(
          input: incoming.stream,
          output: outgoing.sink,
        );

        final received = <String>[];
        final inDone = channel.stream.listen(received.add).asFuture<void>();

        final body1 = utf8.encode('{"text":"λ-calc"}');
        final frame1 = [
          ...ascii.encode('Content-Length: ${body1.length}\r\n\r\n'),
          ...body1,
        ];
        final body2 = utf8.encode('{"id":2}');
        final frame2 = [
          ...ascii.encode('Content-Length: ${body2.length}\r\n\r\n'),
          ...body2,
        ];

        // Split across header delimiter and body, then combine with frame 2.
        incoming.add(frame1.sublist(0, 3));
        incoming.add(frame1.sublist(3, 18));
        incoming.add([...frame1.sublist(18), ...frame2]);
        await incoming.close();
        await inDone;

        check(received).deepEquals(['{"text":"λ-calc"}', '{"id":2}']);

        channel.sink.add('{"out":"é"}');
        await channel.sink.close();
        await outSub.cancel();

        final encoded = utf8.encode('{"out":"é"}');
        check(utf8.decode(collected))
            .equals('Content-Length: ${encoded.length}\r\n\r\n{"out":"é"}');
      },
    );

    test(
      'reports FormatException for invalid header and invalid UTF-8 body',
      () async {
        final incoming = StreamController<List<int>>();
        final outgoing = StreamController<List<int>>();
        unawaited(outgoing.stream.drain<void>());
        final channel = lspFramedChannel(
          input: incoming.stream,
          output: outgoing.sink,
        );

        final errors = <Object>[];
        final received = <String>[];
        final done = Completer<void>();
        channel.stream.listen(
          received.add,
          onError: errors.add,
          onDone: done.complete,
        );

        // Missing/invalid Content-Length header, followed by a valid frame.
        incoming.add(ascii.encode('X-Bad: 1\r\n\r\n'));
        // Invalid UTF-8 byte sequence in body.
        incoming.add([
          ...ascii.encode('Content-Length: 2\r\n\r\n'),
          0xFF,
          0xFE,
        ]);
        // Valid frame still parses afterwards.
        final validBody = ascii.encode('{}');
        incoming.add([
          ...ascii.encode('Content-Length: ${validBody.length}\r\n\r\n'),
          ...validBody,
        ]);
        await incoming.close();
        await done.future;
        await channel.sink.close();

        check(errors.length).equals(2);
        check(errors[0]).isA<FormatException>();
        check(errors[1]).isA<FormatException>();
        check(received).deepEquals(['{}']);
      },
    );
  });

  group('safeByteSink', () {
    test(
      'forwards add, addError, addStream, flushes, and respects closeInner',
      () async {
        final inner = _RecordingSink();
        var flushed = 0;

        final sink = safeByteSink(
          inner,
          onFlush: () async => flushed++,
          closeInner: true,
        );

        sink.add([1, 2]);
        sink.addError(StateError('oops'));
        await sink.addStream(
          Stream.fromIterable([
            [3],
            [4],
          ]),
        );
        await sink.close();
        // Calling close a second time is idempotent.
        await sink.close();
        await sink.done;

        check(inner.events).deepEquals([
          [1, 2],
          [3],
          [4],
        ]);
        check(inner.errors.length).equals(1);
        check(flushed).equals(1);
        check(inner.closeCount).equals(1);

        // Writes after close are ignored.
        sink.add([5]);
        sink.addError(StateError('ignored'));
        await sink.addStream(Stream.value([6]));
        check(inner.events.length).equals(3);
      },
    );

    test('leaves inner sink open when closeInner is false', () async {
      final inner = _RecordingSink();
      final sink = safeByteSink(inner, closeInner: false);
      sink.add([42]);
      await sink.close();
      check(inner.events).deepEquals([
        [42],
      ]);
      check(inner.closeCount).equals(0);
    });

    test(
      'swallows broken-pipe errors on add, addError, flush, and close',
      () async {
        final addThrows = _ThrowingSink(
          throwOnAdd: true,
          throwOnAddError: true,
        );
        final s1 = safeByteSink(addThrows, closeInner: true);
        s1.add([1]);
        s1.addError(StateError('err'));
        await s1.addStream(Stream.value([2]));
        await s1.close();
        await s1.done;
        check(addThrows.closeCount).equals(0);

        final flushThrows = _ThrowingSink(throwOnClose: true);
        final s2 = safeByteSink(
          flushThrows,
          onFlush: () async => throw StateError('broken pipe'),
          closeInner: true,
        );
        await s2.close();
        await s2.done;
        check(flushThrows.closeCount).equals(0);

        final closeThrows = _ThrowingSink(throwOnClose: true);
        final s3 = safeByteSink(closeThrows, closeInner: true);
        await s3.close();
        await s3.done;
        check(closeThrows.closeCount).equals(1);
      },
    );
  });
}

final class _RecordingSink implements StreamSink<List<int>> {
  final List<List<int>> events = [];
  final List<Object> errors = [];
  final Completer<void> _done = Completer<void>();
  int closeCount = 0;

  @override
  void add(List<int> event) => events.add(event);

  @override
  void addError(Object error, [StackTrace? stackTrace]) => errors.add(error);

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      events.add(chunk);
    }
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
}

final class _ThrowingSink implements StreamSink<List<int>> {
  _ThrowingSink({
    this.throwOnAdd = false,
    this.throwOnAddError = false,
    this.throwOnClose = false,
  });

  final bool throwOnAdd;
  final bool throwOnAddError;
  final bool throwOnClose;
  final Completer<void> _done = Completer<void>();
  int closeCount = 0;

  @override
  void add(List<int> event) {
    if (throwOnAdd) throw StateError('add failed');
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (throwOnAddError) throw StateError('addError failed');
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {}

  @override
  Future<void> close() async {
    closeCount++;
    if (throwOnClose) throw StateError('close failed');
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
}
