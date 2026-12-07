
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class RelayClient {
  RelayClient({
    required this.host,
    this.tcpPort = 19134,
    this.udpPort = 19133,
  });

  final String host;
  final int tcpPort;
  final int udpPort;

  static const int headerSize = 60;
  static const int maxPacketSize = 65507;

  static const int typeRegister = 1;
  static const int typeData = 2;
  static const int typeAck = 3;

  static const List<int> magic = [79, 77, 76, 84];

  Socket? _tcp;
  RawDatagramSocket? _udp;

  StreamSubscription<String>? _tcpSubscription;
  StreamSubscription<RawSocketEvent>? _udpSubscription;

  Timer? _heartbeat;

  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();

  Completer<Map<String, dynamic>>? _pendingRequest;

  String? _room;
  String? _token;

  bool _disposed = false;
  bool _udpReady = false;

  Stream<Map<String, dynamic>> get events => _events.stream;

  bool get isConnected => _tcp != null;

  bool get isUdpReady => _udpReady;

  String? get roomCode => _room;
  String? get roomToken => _token;

  // =====================================================
  // TCP
  // =====================================================

  Future<void> _connect() async {
    if (_disposed) {
      throw StateError('RelayClient đã được đóng.');
    }

    if (_tcp != null) return;

    final socket = await Socket.connect(
      host,
      tcpPort,
      timeout: const Duration(seconds: 10),
    );

    _tcp = socket;

    _tcpSubscription = socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      _handleTcpLine,
      onError: (Object error) {
        _emit({
          'type': 'connection_error',
          'message': error.toString(),
        });

        _handleDisconnect();
      },
      onDone: () {
        _emit({'type': 'disconnected'});
        _handleDisconnect();
      },
    );
  }

  Future<Map<String, dynamic>> _sendRequest(
    Map<String, dynamic> message,
  ) async {
    await _connect();

    final socket = _tcp;

    if (socket == null) {
      throw SocketException('Không thể kết nối Relay Server.');
    }

    if (_pendingRequest != null) {
      throw StateError('Đang có yêu cầu khác được xử lý.');
    }

    final completer = Completer<Map<String, dynamic>>();
    _pendingRequest = completer;

    try {
      socket.write('${jsonEncode(message)}\n');
      await socket.flush();

      return await completer.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          _pendingRequest = null;
          throw TimeoutException('Relay Server không phản hồi.');
        },
      );
    } catch (_) {
      if (_pendingRequest == completer) {
        _pendingRequest = null;
      }

      rethrow;
    }
  }

  void _handleTcpLine(String line) {
    if (line.trim().isEmpty) return;

    try {
      final decoded = jsonDecode(line);

      if (decoded is! Map) return;

      final message = Map<String, dynamic>.from(decoded);
      final type = message['type']?.toString();

      if (type == 'created' ||
          type == 'joined' ||
          type == 'pong' ||
          type == 'error') {
        final completer = _pendingRequest;

        if (completer != null && !completer.isCompleted) {
          _pendingRequest = null;
          completer.complete(message);
          return;
        }
      }

      _emit(message);
    } catch (_) {
      // Ignore invalid TCP data.
    }
  }

  void _emit(Map<String, dynamic> event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  // =====================================================
  // ROOM
  // =====================================================

  Future<String> createRoom() async {
    final response = await _sendRequest({
      'type': 'create',
    });

    if (response['type'] != 'created') {
      throw Exception(
        response['message']?.toString() ?? 'Không thể tạo phòng.',
      );
    }

    _room = response['room']?.toString();
    _token = response['token']?.toString();

    _validateRoomData();

    // Host sử dụng UDP socket của MinecraftTunnelService.kt.
    // Không khởi tạo UDP socket thứ hai trong RelayClient.

    return _room!;
  }

  Future<String> joinRoom(String code) async {
    final response = await _sendRequest({
      'type': 'join',
      'room': code,
    });

    if (response['type'] != 'joined') {
      throw Exception(
        response['message']?.toString() ?? 'Không thể tham gia phòng.',
      );
    }

    _room = response['room']?.toString();
    _token = response['token']?.toString();

    _validateRoomData();

    await _startUdp();

    return _room!;
  }

  void _validateRoomData() {
    final room = _room;
    final token = _token;

    if (room == null || !RegExp(r'^\d{6}$').hasMatch(room)) {
      throw Exception('Mã phòng không hợp lệ.');
    }

    if (token == null ||
        !RegExp(r'^[a-f0-9]{48}$').hasMatch(token)) {
      throw Exception('Token phòng không hợp lệ.');
    }
  }

  // =====================================================
  // BINARY UDP
  // =====================================================

  Uint8List _buildPacket(
    int type, [
    List<int> payload = const [],
  ]) {
    final room = _room;
    final token = _token;

    if (room == null || token == null) {
      throw StateError('Chưa có thông tin phòng.');
    }

    if (payload.length > maxPacketSize - headerSize) {
      throw ArgumentError('Gói UDP vượt quá kích thước cho phép.');
    }

    final packet = Uint8List(headerSize + payload.length);

    packet.setRange(0, 4, magic);

    packet[4] = 1;
    packet[5] = type;

    packet.setRange(6, 12, ascii.encode(room));
    packet.setRange(12, 60, ascii.encode(token));

    if (payload.isNotEmpty) {
      packet.setRange(headerSize, packet.length, payload);
    }

    return packet;
  }

  Future<void> _startUdp() async {
    _heartbeat?.cancel();
    await _udpSubscription?.cancel();

    _udp?.close();
    _udp = null;
    _udpReady = false;

    final room = _room;
    final token = _token;

    if (room == null || token == null) {
      throw StateError('Chưa có thông tin phòng.');
    }

    final udp = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      0,
    );

    _udp = udp;

    _udpSubscription = udp.listen(
      (event) {
        if (event != RawSocketEvent.read) return;

        Datagram? datagram;

        while ((datagram = udp.receive()) != null) {
          _handleUdpPacket(datagram!.data);
        }
      },
      onError: (Object error) {
        _emit({
          'type': 'udp_error',
          'message': error.toString(),
        });
      },
    );

    _sendRegistration();

    // Re-register periodically in case NAT mapping expires
    // or the initial registration packet is lost.
    _heartbeat = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (_udp != null) {
          _sendRegistration();
        }
      },
    );
  }

  void _sendRegistration() {
    final udp = _udp;

    if (udp == null) return;

    try {
      final packet = _buildPacket(typeRegister);

      udp.send(
        packet,
        InternetAddress(host),
        udpPort,
      );
    } catch (e) {
      _emit({
        'type': 'udp_error',
        'message': e.toString(),
      });
    }
  }

  void _handleUdpPacket(Uint8List data) {
    if (data.length < headerSize) return;

    if (data.length > maxPacketSize) return;

    for (int i = 0; i < 4; i++) {
      if (data[i] != magic[i]) return;
    }

    if (data[4] != 1) return;

    final type = data[5];

    final room = ascii.decode(data.sublist(6, 12));
    final token = ascii.decode(data.sublist(12, 60));

    if (room != _room || token != _token) return;

    if (type == typeAck) {
      if (!_udpReady) {
        _udpReady = true;

        _emit({
          'type': 'udp_ready',
          'room': room,
        });
      }

      return;
    }

    if (type != typeData) return;

    final payload = Uint8List.fromList(
      data.sublist(headerSize),
    );

    _emit({
      'type': 'udp_packet',
      'room': room,
      'payload': payload,
      'length': payload.length,
    });
  }

  // Send arbitrary binary bytes.
  void sendUdpBytes(List<int> bytes) {
    final udp = _udp;

    if (udp == null) {
      throw StateError('UDP chưa sẵn sàng.');
    }

    final packet = _buildPacket(typeData, bytes);

    udp.send(
      packet,
      InternetAddress(host),
      udpPort,
    );
  }

  // Backward-compatible string method.
  void sendUdpPayload(String payload) {
    sendUdpBytes(utf8.encode(payload));
  }

  // =====================================================
  // TCP PING
  // =====================================================

  Future<void> ping() async {
    final response = await _sendRequest({
      'type': 'ping',
    });

    if (response['type'] != 'pong') {
      throw Exception(
        response['message']?.toString() ?? 'Ping thất bại.',
      );
    }
  }

  // =====================================================
  // DISCONNECT
  // =====================================================

  void _handleDisconnect() {
    _tcp = null;

    _heartbeat?.cancel();
    _heartbeat = null;

    _udpReady = false;

    _udpSubscription?.cancel();
    _udpSubscription = null;

    _udp?.close();
    _udp = null;

    _room = null;
    _token = null;

    final completer = _pendingRequest;
    _pendingRequest = null;

    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        SocketException('Kết nối Relay Server đã đóng.'),
      );
    }
  }

  Future<void> disconnect() async {
    _heartbeat?.cancel();
    _heartbeat = null;

    final subscription = _tcpSubscription;
    final socket = _tcp;

    _tcpSubscription = null;
    _tcp = null;

    await _udpSubscription?.cancel();
    _udpSubscription = null;

    _udp?.close();
    _udp = null;

    _udpReady = false;

    _room = null;
    _token = null;

    final completer = _pendingRequest;
    _pendingRequest = null;

    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        SocketException('Đã ngắt kết nối Relay Server.'),
      );
    }

    await subscription?.cancel();
    await socket?.close();
  }

  Future<void> dispose() async {
    if (_disposed) return;

    _disposed = true;

    await disconnect();
    await _events.close();
  }
}
