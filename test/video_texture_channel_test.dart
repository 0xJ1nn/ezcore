// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ezcore/emu/video_texture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(videoChannelName);
  final calls = <MethodCall>[];
  int? attachedAddress;
  bool publishResult = true;

  setUp(() {
    calls.clear();
    attachedAddress = null;
    publishResult = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'attach':
          attachedAddress = call.arguments as int;
          return true;
        case 'create':
          return 42;
        case 'frameReady':
          return publishResult;
        case 'stats':
          return <String, int>{
            'framesPublished': 7,
            'framesDropped': 1,
            'width': 256,
            'height': 240,
          };
        default:
          return null;
      }
    });
  });

  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  test('open attaches the session before creating the texture', () async {
    final texture = DesktopVideoTexture(isDesktop: true);
    expect(await texture.open(0x1234), 42);
    expect(texture.textureId, 42);
    expect(attachedAddress, 0x1234);
    expect(calls.map((c) => c.method), ['attach', 'create']);
  });

  test('frameReady reports the measured publish result', () async {
    final texture = DesktopVideoTexture(isDesktop: true);
    await texture.open(0x1234);
    calls.clear();
    publishResult = false;
    expect(await texture.frameReady(), isFalse);
    expect(calls.map((c) => c.method), ['frameReady']);
    publishResult = true;
    expect(await texture.frameReady(), isTrue);
  });

  test('settle waits for the answer to the last frame request', () async {
    final texture = DesktopVideoTexture(isDesktop: true);
    await texture.settle();
    await texture.open(0x1234);
    final answer = Completer<bool>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) => answer.future);
    unawaited(texture.frameReady());
    var settled = false;
    final waiting = texture.settle().then((_) => settled = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(settled, isFalse);
    answer.complete(true);
    await waiting;
    expect(settled, isTrue);
  });

  test('stats reads the native counters as integers', () async {
    final texture = DesktopVideoTexture(isDesktop: true);
    await texture.open(1);
    final stats = await texture.stats();
    expect(stats, {
      'framesPublished': 7,
      'framesDropped': 1,
      'width': 256,
      'height': 240,
    });
  });

  test('a missing native channel leaves the player on decoded frames',
      () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    final texture = DesktopVideoTexture(isDesktop: true);
    expect(await texture.open(0x1234), isNull);
    expect(texture.textureId, isNull);
    expect(await texture.frameReady(), isFalse);
  });

  test('non-desktop targets never call the desktop channel', () async {
    final texture = DesktopVideoTexture(isDesktop: false);
    expect(await texture.open(0x1234), isNull);
    expect(calls, isEmpty);
  });

  test('Android surface creation failure leaves no window to release', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'create') {
        throw PlatformException(code: 'video', message: 'no surface');
      }
      return null;
    });
    final video = VideoTextureController(enabled: true);
    await video.create(240, 160);
    expect(video.textureId, isNull);
    expect(video.window, isNull);
    expect(video.active, isFalse);
    expect(video.error, isNotNull);
    await video.release();
    // No texture was created, so there is nothing to tell the platform.
    expect(calls.map((c) => c.method), ['create']);
  });

  test('Android releases its window handle once and clears it', () async {
    int releases = 0;
    Object? releasedId;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'create') {
        return <String, Object>{
          'textureId': 42,
          'window': 99,
          'width': call.arguments['width'] as int,
          'height': call.arguments['height'] as int,
        };
      }
      if (call.method == 'release') {
        releases++;
        releasedId = call.arguments is Map
            ? (call.arguments as Map)['textureId']
            : null;
        return null;
      }
      return null;
    });
    final video = VideoTextureController(enabled: true);
    await video.create(240, 160);
    expect(video.textureId, 42);
    expect(video.window, 99);
    await video.release();
    expect(video.textureId, isNull);
    expect(video.window, isNull);
    await video.release();
    expect(releases, 1);
    expect(releasedId, 42);
  });
}
