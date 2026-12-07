
import 'package:flutter/services.dart';

class MinecraftUdpService {
  static const MethodChannel _channel =
      MethodChannel('com.omletreborn/minecraft_udp');

  // UDP diagnostic cũ
  Future<Map<String, dynamic>> start({int port = 19135}) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'startUdp',
      <String, dynamic>{'port': port},
    );

    return result ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> status() async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'getUdpStatus',
    );

    return result ?? <String, dynamic>{};
  }

  Future<void> stop() async {
    await _channel.invokeMethod<void>('stopUdp');
  }

  // Minecraft Tunnel
  Future<Map<String, dynamic>> startTunnel({
    required String host,
    required String room,
    required String token,
    int port = 19133,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'startTunnel',
      <String, dynamic>{
        'host': host,
        'room': room,
        'token': token,
        'port': port,
      },
    );

    return result ?? <String, dynamic>{};
  }

  Future<void> stopTunnel() async {
    await _channel.invokeMethod<void>('stopTunnel');
  }
}
