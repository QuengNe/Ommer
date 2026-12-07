import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'firebase_options.dart';
import 'relay_client.dart';
import 'minecraft_udp_service.dart';


const orange = Color(0xFFFF7043);
const background = Color(0xFF10111A);
const surface = Color(0xFF1C1E2B);
const muted = Color(0xFF9A9CAF);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  runApp(const OmletReborn());
}

// ======================================================
// APP
// ======================================================

class OmletReborn extends StatelessWidget {
  const OmletReborn({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Omlet Reborn',
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: background,
        colorScheme: ColorScheme.fromSeed(
          seedColor: orange,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const AuthGate(),
    );
  }
}

// ======================================================
// AUTH GATE
// ======================================================

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(
              child: CircularProgressIndicator(color: orange),
            ),
          );
        }

        if (snapshot.hasError) {
          return const Scaffold(
            body: Center(
              child: Text('Không thể kiểm tra trạng thái tài khoản.'),
            ),
          );
        }

        final user = snapshot.data;

        if (user == null) {
          return const LoginPage();
        }

        return MainScreen(user: user);
      },
    );
  }
}

// ======================================================
// LOGIN PAGE
// ======================================================

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final formKey = GlobalKey<FormState>();

  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  final confirmController = TextEditingController();

  bool isRegister = false;
  bool hidePassword = true;
  bool hideConfirm = true;
  bool loading = false;

  @override
  void dispose() {
    nameController.dispose();
    emailController.dispose();
    passwordController.dispose();
    confirmController.dispose();
    super.dispose();
  }

  void showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String firebaseError(FirebaseAuthException e) {
    switch (e.code) {
      case 'email-already-in-use':
        return 'Email này đã được đăng ký.';
      case 'invalid-email':
        return 'Địa chỉ email không hợp lệ.';
      case 'weak-password':
        return 'Mật khẩu quá yếu. Hãy sử dụng mật khẩu mạnh hơn.';
      case 'user-not-found':
        return 'Không tìm thấy tài khoản này.';
      case 'wrong-password':
      case 'invalid-credential':
        return 'Email hoặc mật khẩu không chính xác.';
      case 'user-disabled':
        return 'Tài khoản này đã bị vô hiệu hóa.';
      case 'network-request-failed':
        return 'Không có kết nối mạng. Hãy thử lại.';
      case 'too-many-requests':
        return 'Bạn thử quá nhiều lần. Vui lòng chờ một lúc.';
      case 'operation-not-allowed':
        return 'Phương thức đăng nhập Email/Password chưa được bật trong Firebase.';
      default:
        return e.message ?? 'Đã xảy ra lỗi. Vui lòng thử lại.';
    }
  }

  Future<void> submit() async {
    if (loading) return;
    if (!formKey.currentState!.validate()) return;

    setState(() => loading = true);

    try {
      final email = emailController.text.trim();
      final password = passwordController.text;

      if (isRegister) {
        final credential = await FirebaseAuth.instance
            .createUserWithEmailAndPassword(
          email: email,
          password: password,
        );

        final name = nameController.text.trim();
        final user = credential.user;

        if (user == null) {
          throw Exception('Không lấy được thông tin tài khoản vừa tạo.');
        }

        await user.updateDisplayName(name);

        await FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .set({
          'uid': user.uid,
          'username': name,
          'email': user.email ?? email,
          'avatar': '',
          'bio': '',
          'status': 'active',
          'createdAt': FieldValue.serverTimestamp(),
        });

        await user.reload();
      } else {
        final credential =
            await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: email,
          password: password,
        );

        final user = credential.user;

        if (user != null) {
          final profileRef = FirebaseFirestore.instance
              .collection('users')
              .doc(user.uid);

          final profileSnapshot = await profileRef.get();

          if (!profileSnapshot.exists) {
            final fallbackName = user.displayName?.trim().isNotEmpty == true
                ? user.displayName!.trim()
                : (user.email?.split('@').first ?? 'Game thủ Omlet');

            await profileRef.set({
              'uid': user.uid,
              'username': fallbackName,
              'email': user.email ?? email,
              'avatar': '',
              'bio': '',
              'status': 'active',
              'createdAt': FieldValue.serverTimestamp(),
            });
          }
        }
      }
    } on FirebaseAuthException catch (e) {
      showMessage(firebaseError(e));
    } on FirebaseException catch (e) {
      showMessage(
        'Tài khoản đã được xác thực nhưng chưa lưu được hồ sơ. '
        'Hãy kiểm tra Firestore Rules và kết nối mạng. '
        'Chi tiết: ${e.message ?? e.code}',
      );
    } catch (e) {
      showMessage('Đã xảy ra lỗi: $e');
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  Future<void> resetPassword() async {
    final email = emailController.text.trim();

    if (email.isEmpty ||
        !RegExp(r'^[^@]+@[^@]+\.[^@]+$').hasMatch(email)) {
      showMessage('Hãy nhập email hợp lệ trước.');
      return;
    }

    try {
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
      showMessage('Đã gửi email đặt lại mật khẩu. Hãy kiểm tra hộp thư.');
    } on FirebaseAuthException catch (e) {
      showMessage(firebaseError(e));
    } catch (e) {
      showMessage('Không thể gửi email đặt lại mật khẩu.');
    }
  }

  InputDecoration decoration(String hint, IconData icon) {
    return InputDecoration(
      hintText: hint,
      prefixIcon: Icon(icon, color: muted),
      filled: true,
      fillColor: surface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide(
          color: Colors.white.withValues(alpha: 0.05),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: const BorderSide(color: orange),
      ),
    );
  }

  Widget fieldLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 13,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(25),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Form(
                key: formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 20),

                    Center(
                      child: Container(
                        width: 85,
                        height: 85,
                        decoration: BoxDecoration(
                          color: orange,
                          borderRadius: BorderRadius.circular(25),
                        ),
                        child: const Icon(
                          Icons.sports_esports,
                          color: Colors.white,
                          size: 45,
                        ),
                      ),
                    ),

                    const SizedBox(height: 20),

                    const Center(
                      child: Text(
                        'OMLET REBORN',
                        style: TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 2,
                        ),
                      ),
                    ),

                    const SizedBox(height: 8),

                    const Center(
                      child: Text(
                        'GAMING COMMUNITY',
                        style: TextStyle(
                          color: orange,
                          letterSpacing: 2,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),

                    const SizedBox(height: 40),

                    Text(
                      isRegister ? 'Tạo tài khoản' : 'Chào mừng trở lại!',
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                      ),
                    ),

                    const SizedBox(height: 8),

                    Text(
                      isRegister
                          ? 'Tham gia cộng đồng Omlet Reborn.'
                          : 'Đăng nhập để tiếp tục hành trình gaming.',
                      style: const TextStyle(color: muted),
                    ),

                    const SizedBox(height: 30),

                    if (isRegister) ...[
                      fieldLabel('Tên hiển thị'),
                      const SizedBox(height: 8),

                      TextFormField(
                        controller: nameController,
                        decoration: decoration(
                          'Tên của bạn',
                          Icons.person_outline,
                        ),
                        validator: (value) {
                          if (isRegister &&
                              (value == null || value.trim().isEmpty)) {
                            return 'Vui lòng nhập tên';
                          }
                          return null;
                        },
                      ),

                      const SizedBox(height: 18),
                    ],

                    fieldLabel('Email'),
                    const SizedBox(height: 8),

                    TextFormField(
                      controller: emailController,
                      keyboardType: TextInputType.emailAddress,
                      decoration: decoration(
                        'example@email.com',
                        Icons.email_outlined,
                      ),
                      validator: (value) {
                        if (value == null ||
                            !RegExp(r'^[^@]+@[^@]+\.[^@]+$')
                                .hasMatch(value.trim())) {
                          return 'Email không hợp lệ';
                        }
                        return null;
                      },
                    ),

                    const SizedBox(height: 18),

                    fieldLabel('Mật khẩu'),
                    const SizedBox(height: 8),

                    TextFormField(
                      controller: passwordController,
                      obscureText: hidePassword,
                      decoration: decoration(
                        'Ít nhất 6 ký tự',
                        Icons.lock_outline,
                      ).copyWith(
                        suffixIcon: IconButton(
                          onPressed: () {
                            setState(() {
                              hidePassword = !hidePassword;
                            });
                          },
                          icon: Icon(
                            hidePassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                          ),
                        ),
                      ),
                      validator: (value) {
                        if (value == null || value.length < 6) {
                          return 'Mật khẩu cần ít nhất 6 ký tự';
                        }
                        return null;
                      },
                    ),

                    if (isRegister) ...[
                      const SizedBox(height: 18),

                      fieldLabel('Xác nhận mật khẩu'),
                      const SizedBox(height: 8),

                      TextFormField(
                        controller: confirmController,
                        obscureText: hideConfirm,
                        decoration: decoration(
                          'Nhập lại mật khẩu',
                          Icons.lock_outline,
                        ).copyWith(
                          suffixIcon: IconButton(
                            onPressed: () {
                              setState(() {
                                hideConfirm = !hideConfirm;
                              });
                            },
                            icon: Icon(
                              hideConfirm
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (value != passwordController.text) {
                            return 'Mật khẩu không trùng khớp';
                          }
                          return null;
                        },
                      ),
                    ],

                    const SizedBox(height: 15),

                    if (!isRegister)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: loading ? null : resetPassword,
                          child: const Text(
                            'Quên mật khẩu?',
                            style: TextStyle(color: orange),
                          ),
                        ),
                      ),

                    const SizedBox(height: 15),

                    SizedBox(
                      height: 52,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: orange,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15),
                          ),
                        ),
                        onPressed: loading ? null : submit,
                        child: loading
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Text(
                                isRegister ? 'TẠO TÀI KHOẢN' : 'ĐĂNG NHẬP',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 1,
                                ),
                              ),
                      ),
                    ),

                    const SizedBox(height: 20),

                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          isRegister
                              ? 'Đã có tài khoản?'
                              : 'Chưa có tài khoản?',
                          style: const TextStyle(color: muted),
                        ),
                        TextButton(
                          onPressed: loading
                              ? null
                              : () {
                                  setState(() {
                                    isRegister = !isRegister;
                                    formKey.currentState?.reset();
                                  });
                                },
                          child: Text(
                            isRegister ? 'Đăng nhập' : 'Đăng ký',
                            style: const TextStyle(
                              color: orange,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


// ======================================================
// MAIN SCREEN
// ======================================================

class MainScreen extends StatefulWidget {
  final User user;

  const MainScreen({
    super.key,
    required this.user,
  });

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int selectedIndex = 0;

  void changeTab(int index) {
    setState(() {
      selectedIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(user: widget.user),
      const MinecraftPage(),
      const MessagesPage(),
      ProfilePage(user: widget.user),
    ];

    return Scaffold(
      body: IndexedStack(
        index: selectedIndex,
        children: pages,
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: surface,
          border: Border(
            top: BorderSide(
              color: Colors.white.withValues(alpha: 0.06),
            ),
          ),
        ),
        child: NavigationBar(
          backgroundColor: surface,
          indicatorColor: orange.withValues(alpha: 0.18),
          selectedIndex: selectedIndex,
          onDestinationSelected: changeTab,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home, color: orange),
              label: 'Trang chủ',
            ),
            NavigationDestination(
              icon: Icon(Icons.sports_esports_outlined),
              selectedIcon: Icon(Icons.sports_esports, color: orange),
              label: 'Minecraft',
            ),
            NavigationDestination(
              icon: Icon(Icons.chat_bubble_outline),
              selectedIcon: Icon(Icons.chat_bubble, color: orange),
              label: 'Tin nhắn',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline),
              selectedIcon: Icon(Icons.person, color: orange),
              label: 'Hồ sơ',
            ),
          ],
        ),
      ),
    );
  }
}

// ======================================================
// COMMON WIDGETS
// ======================================================

Widget sectionTitle(String title, {String? subtitle}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.bold,
        ),
      ),
      if (subtitle != null) ...[
        const SizedBox(height: 5),
        Text(
          subtitle,
          style: const TextStyle(
            color: muted,
            fontSize: 12,
          ),
        ),
      ],
    ],
  );
}

Widget appCard({
  required Widget child,
  EdgeInsets padding = const EdgeInsets.all(16),
}) {
  return Container(
    width: double.infinity,
    padding: padding,
    decoration: BoxDecoration(
      color: surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(
        color: Colors.white.withValues(alpha: 0.05),
      ),
    ),
    child: child,
  );
}

// ======================================================
// HOME PAGE
// ======================================================

class HomePage extends StatelessWidget {
  final User user;

  const HomePage({
    super.key,
    required this.user,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 45,
                  height: 45,
                  decoration: BoxDecoration(
                    color: orange,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.sports_esports,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'OMLET REBORN',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                        ),
                      ),
                      Text(
                        'Gaming Community',
                        style: TextStyle(
                          color: muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Thông báo sẽ được phát triển sau.'),
                      ),
                    );
                  },
                  icon: const Icon(Icons.notifications_none),
                ),
              ],
            ),

            const SizedBox(height: 28),

            StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance
                  .collection('users')
                  .doc(user.uid)
                  .snapshots(),
              builder: (context, snapshot) {
                final data = snapshot.data?.data();

                final username =
                    data?['username'] ?? user.displayName ?? 'Game thủ';

                return appCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'CHÀO MỪNG TRỞ LẠI',
                        style: TextStyle(
                          color: orange,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.5,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Xin chào, $username!',
                        style: const TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Kết nối với bạn bè và khám phá thế giới Minecraft.',
                        style: TextStyle(
                          color: muted,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: orange,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          'OMLET REBORN',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),

            const SizedBox(height: 28),

            sectionTitle(
              'Khám phá',
              subtitle: 'Những tính năng của cộng đồng',
            ),

            const SizedBox(height: 15),

            Row(
              children: [
                Expanded(
                  child: _HomeFeatureCard(
                    icon: Icons.sports_esports,
                    title: 'Minecraft',
                    description: 'Phòng chơi và cộng đồng',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _HomeFeatureCard(
                    icon: Icons.chat,
                    title: 'Tin nhắn',
                    description: 'Trò chuyện cùng bạn bè',
                  ),
                ),
              ],
            ),

            const SizedBox(height: 28),

            sectionTitle(
              'Hoạt động cộng đồng',
              subtitle: 'Không gian dành cho game thủ',
            ),

            const SizedBox(height: 15),

            appCard(
              child: Column(
                children: [
                  const Icon(
                    Icons.groups_rounded,
                    color: orange,
                    size: 40,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Cộng đồng Omlet Reborn',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 7),
                  const Text(
                    'Nơi kết nối, chia sẻ và cùng nhau chơi game.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: muted),
                  ),
                  const SizedBox(height: 15),
                  const Text(
                    'Các hoạt động cộng đồng sẽ được bổ sung trong những phiên bản tiếp theo.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: muted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeFeatureCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;

  const _HomeFeatureCard({
    required this.icon,
    required this.title,
    required this.description,
  });

  @override
  Widget build(BuildContext context) {
    return appCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: orange, size: 30),
          const SizedBox(height: 15),
          Text(
            title,
            style: const TextStyle(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            description,
            style: const TextStyle(
              color: muted,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

// ======================================================
// MINECRAFT PAGE
// ======================================================



class MinecraftPage extends StatefulWidget {
  const MinecraftPage({super.key});

  @override
  State<MinecraftPage> createState() => _MinecraftPageState();
}

class _MinecraftPageState extends State<MinecraftPage> {
  static const String relayHost = '192.168.1.11';
  static const int androidDiagnosticPort = 19135;

  final TextEditingController roomController = TextEditingController();
  late final RelayClient relay;
  final MinecraftUdpService udpDiagnostic = MinecraftUdpService();

  StreamSubscription<Map<String, dynamic>>? eventSubscription;

  bool loading = false;
  bool connected = false;
  bool udpListening = false;

  String? roomCode;
  String role = '';
  String status = 'Chưa kết nối máy chủ';

  String udpStatus = 'Chưa mở cổng UDP trên điện thoại';
  int udpReceivedPackets = 0;
  int udpReceivedBytes = 0;
  String udpLastPacket = '';

  String? guestProxyEndpoint;

  @override
  void initState() {
    super.initState();

    relay = RelayClient(host: relayHost);

    eventSubscription = relay.events.listen((event) {
      if (!mounted) return;

      final type = event['type'];

      if (type == 'udp_ready') {
        setState(() {
          status = 'UDP OMLT đã đăng ký thành công.';
        });
      } else if (type == 'udp_packet') {
        setState(() {
          status = 'Relay nhận ${event['length'] ?? 0} byte UDP.';
        });
      } else if (type == 'guest_joined') {
        setState(() {
          status = 'Có người chơi vừa tham gia phòng!';
        });

        showMessage('Một người chơi đã vào phòng của bạn.');
      } else if (type == 'host_disconnected') {
        setState(() {
          connected = false;
          roomCode = null;
          guestProxyEndpoint = null;
          status = 'Chủ phòng đã ngắt kết nối.';
        });
      } else if (type == 'disconnected') {
        setState(() {
          connected = false;
          guestProxyEndpoint = null;
          status = 'Mất kết nối đến máy chủ.';
        });
      } else if (type == 'connection_error') {
        setState(() {
          connected = false;
          status = 'Lỗi kết nối máy chủ: ${event['message'] ?? ''}';
        });
      } else if (type == 'udp_error') {
        setState(() {
          status = 'Lỗi UDP Relay: ${event['message'] ?? ''}';
        });
      }
    });
  }

  @override
  void dispose() {
    roomController.dispose();
    eventSubscription?.cancel();
    udpDiagnostic.stop();
    relay.dispose();
    super.dispose();
  }

  void showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  // =====================================================
  // ANDROID UDP DIAGNOSTIC
  // =====================================================

  Future<void> startAndroidUdpDiagnostic() async {
    if (udpListening) return;

    try {
      final result = await udpDiagnostic.start(
        port: androidDiagnosticPort,
      );

      if (!mounted) return;

      setState(() {
        udpListening = true;
        udpStatus = 'Đang lắng nghe UDP tại cổng $androidDiagnosticPort';
        udpReceivedPackets =
            (result['receivedPackets'] as num?)?.toInt() ?? 0;
        udpReceivedBytes =
            (result['receivedBytes'] as num?)?.toInt() ?? 0;
      });

      showMessage('Đã mở cổng UDP chẩn đoán trên điện thoại.');
    } catch (e) {
      if (!mounted) return;

      setState(() {
        udpStatus = 'Không mở được UDP: $e';
      });

      showMessage('Lỗi mở UDP: $e');
    }
  }

  Future<void> refreshAndroidUdpStatus() async {
    try {
      final result = await udpDiagnostic.status();

      if (!mounted) return;

      setState(() {
        udpListening = result['running'] == true;

        udpReceivedPackets =
            (result['receivedPackets'] as num?)?.toInt() ?? 0;

        udpReceivedBytes =
            (result['receivedBytes'] as num?)?.toInt() ?? 0;

        udpLastPacket = result['lastPacket']?.toString() ?? '';

        udpStatus = udpListening
            ? 'Đang lắng nghe UDP tại cổng ${result['port']}'
            : 'UDP chẩn đoán đang tắt';
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        udpStatus = 'Không đọc được trạng thái UDP: $e';
      });
    }
  }

  Future<void> stopAndroidUdpDiagnostic() async {
    try {
      await udpDiagnostic.stop();
    } catch (_) {}

    if (!mounted) return;

    setState(() {
      udpListening = false;
      udpStatus = 'Đã đóng cổng UDP chẩn đoán';
    });
  }

  // =====================================================
  // HOST TUNNEL
  // =====================================================

  Future<void> startHostTunnel() async {
    final room = relay.roomCode;
    final token = relay.roomToken;

    if (room == null || token == null) {
      throw Exception('Không tìm thấy mã phòng hoặc room token.');
    }

    final result = await udpDiagnostic.startTunnel(
      host: relayHost,
      room: room,
      token: token,
      port: 19133,
    );

    debugPrint('HOST TUNNEL STARTED: $result');
  }

  // =====================================================
  // CREATE ROOM
  // =====================================================

  Future<void> createRoom() async {
    if (loading || connected) return;

    setState(() {
      loading = true;
      status = 'Đang tạo phòng...';
    });

    try {
      final code = await relay.createRoom();

      await startHostTunnel();

      if (!mounted) return;

      setState(() {
        roomCode = code;
        role = 'Chủ phòng';
        connected = true;
        guestProxyEndpoint = null;
        status = 'Đã tạo phòng Relay và khởi động Host Tunnel.';
      });

      showMessage('Đã tạo phòng Minecraft.');
    } catch (e) {
      if (!mounted) return;

      setState(() {
        status = 'Không thể tạo phòng: $e';
      });

      showMessage('Lỗi: $e');
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  // =====================================================
  // JOIN ROOM
  // =====================================================

  Future<void> joinRoom() async {
    if (loading || connected) return;

    final code = roomController.text.trim();

    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      showMessage('Mã phòng phải gồm 6 chữ số.');
      return;
    }

    setState(() {
      loading = true;
      status = 'Đang tham gia phòng...';
    });

    try {
      final joinedCode = await relay.joinRoom(code);

      final proxyEndpoint = relay.proxyEndpoint;

      if (proxyEndpoint == null) {
        throw Exception('Không nhận được địa chỉ UDP proxy từ Relay.');
      }

      if (!mounted) return;

      setState(() {
        roomCode = joinedCode;
        role = 'Người tham gia';
        connected = true;
        guestProxyEndpoint = proxyEndpoint;

        status = 'Đã vào phòng Relay. Đã nhận UDP proxy.';
      });

      showMessage(
        'Đã tham gia phòng $joinedCode. Proxy: $proxyEndpoint',
      );

      debugPrint('GUEST ROOM: $joinedCode');
      debugPrint('GUEST TOKEN: ${relay.roomToken}');
      debugPrint('GUEST PROXY: $proxyEndpoint');
    } catch (e) {
      if (!mounted) return;

      setState(() {
        status = 'Không thể tham gia phòng: $e';
      });

      showMessage('Lỗi: $e');
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  // =====================================================
  // CONNECTION TEST
  // =====================================================

  Future<void> testConnection() async {
    if (!connected) return;

    try {
      await relay.ping();

      if (!mounted) return;

      if (role == 'Người tham gia') {
        setState(() {
          status = 'TCP OK. Guest proxy: ${relay.proxyEndpoint}';
        });

        showMessage(
          'TCP Relay OK. Đã nhận thông tin UDP proxy.',
        );
      } else {
        setState(() {
          status = 'TCP OK. Host Tunnel đang chạy trên Android.';
        });

        showMessage(
          'TCP Relay OK. Kiểm tra UDP Tunnel qua log Android.',
        );
      }
    } catch (e) {
      showMessage('Kiểm tra Relay thất bại: $e');
    }
  }

  // =====================================================
  // LEAVE ROOM
  // =====================================================

  Future<void> leaveRoom() async {
    if (loading) return;

    setState(() {
      loading = true;
    });

    try {
      await relay.disconnect();

      if (!mounted) return;

      setState(() {
        connected = false;
        roomCode = null;
        role = '';
        guestProxyEndpoint = null;
        status = 'Đã ngắt kết nối.';
      });
    } catch (e) {
      if (!mounted) return;

      showMessage('Lỗi khi rời phòng: $e');
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  // =====================================================
  // STATUS CARD
  // =====================================================

  Widget statusCard() => appCard(
        child: Row(
          children: [
            Icon(
              connected ? Icons.cloud_done : Icons.cloud_off,
              color: connected ? Colors.greenAccent : muted,
              size: 30,
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'TRẠNG THÁI RELAY',
                    style: TextStyle(
                      color: muted,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    status,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            if (loading)
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  color: orange,
                  strokeWidth: 2,
                ),
              ),
          ],
        ),
      );

  // =====================================================
  // UDP DIAGNOSTIC CARD
  // =====================================================

  Widget androidUdpDiagnosticCard() => appCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.phonelink_ring, color: orange),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'KIỂM TRA UDP TRÊN ĐIỆN THOẠI',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Mở một cổng UDP riêng trên Android để kiểm tra khả năng '
              'nhận dữ liệu từ máy tính. Cổng này độc lập với UDP Relay '
              '19133 và Minecraft 19132.',
              style: TextStyle(
                color: muted,
                fontSize: 12,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              udpStatus,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 5),
            Text(
              'Gói nhận: $udpReceivedPackets • Dữ liệu: $udpReceivedBytes byte',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            if (udpLastPacket.isNotEmpty) ...[
              const SizedBox(height: 6),
              SelectableText(
                'Gói cuối: $udpLastPacket',
                style: const TextStyle(
                  color: orange,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed:
                      udpListening ? null : startAndroidUdpDiagnostic,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('MỞ UDP'),
                ),
                OutlinedButton.icon(
                  onPressed:
                      udpListening ? refreshAndroidUdpStatus : null,
                  icon: const Icon(Icons.refresh),
                  label: const Text('LÀM MỚI'),
                ),
                TextButton.icon(
                  onPressed:
                      udpListening ? stopAndroidUdpDiagnostic : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('DỪNG'),
                ),
              ],
            ),
          ],
        ),
      );

  // =====================================================
  // ROOM CARD
  // =====================================================

  Widget roomCard() => appCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'PHÒNG CỦA BẠN',
              style: TextStyle(
                color: orange,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Mã phòng',
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 5),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    roomCode ?? '',
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 5,
                      color: orange,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: roomCode == null
                      ? null
                      : () async {
                          await Clipboard.setData(
                            ClipboardData(text: roomCode!),
                          );
                          showMessage('Đã sao chép mã phòng!');
                        },
                  icon: const Icon(Icons.copy),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              role,
              style: const TextStyle(color: muted),
            ),
            if (guestProxyEndpoint != null) ...[
              const SizedBox(height: 12),
              const Text(
                'GUEST UDP PROXY',
                style: TextStyle(
                  color: orange,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
              const SizedBox(height: 5),
              SelectableText(
                guestProxyEndpoint!,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 5),
              const Text(
                'Đã nhận endpoint từ Relay. Android Tunnel raw UDP '
                'sẽ được tích hợp ở bước Kotlin tiếp theo.',
                style: TextStyle(
                  color: muted,
                  fontSize: 11,
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: loading ? null : testConnection,
                icon: const Icon(Icons.wifi_tethering),
                label: const Text('KIỂM TRA RELAY'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                ),
                onPressed: loading ? null : leaveRoom,
                icon: const Icon(Icons.exit_to_app),
                label: const Text('RỜI PHÒNG'),
              ),
            ),
          ],
        ),
      );

  // =====================================================
  // PAGE
  // =====================================================

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            sectionTitle(
              'Minecraft',
              subtitle: 'Tạo phòng và kết nối qua Omlet Reborn Relay',
            ),
            const SizedBox(height: 20),
            appCard(
              child: Column(
                children: [
                  const Icon(
                    Icons.sports_esports,
                    color: orange,
                    size: 52,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Omlet Reborn Multiplayer',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Tạo phòng riêng hoặc nhập mã phòng để kết nối '
                    'với người chơi khác.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: muted,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            statusCard(),
            const SizedBox(height: 18),
            androidUdpDiagnosticCard(),
            const SizedBox(height: 25),
            if (connected && roomCode != null)
              roomCard()
            else ...[
              sectionTitle(
                'Tạo phòng mới',
                subtitle: 'Bạn sẽ trở thành chủ phòng',
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: orange,
                  ),
                  onPressed: loading ? null : createRoom,
                  icon: const Icon(Icons.add_circle_outline),
                  label: const Text(
                    'TẠO PHÒNG',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              sectionTitle(
                'Tham gia phòng',
                subtitle: 'Nhập mã 6 chữ số do bạn bè cung cấp',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: roomController,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: InputDecoration(
                  hintText: 'Ví dụ: 123456',
                  counterText: '',
                  prefixIcon: const Icon(Icons.meeting_room_outlined),
                  filled: true,
                  fillColor: surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(15),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: OutlinedButton.icon(
                  onPressed: loading ? null : joinRoom,
                  icon: const Icon(Icons.login),
                  label: const Text(
                    'THAM GIA PHÒNG',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 25),
            appCard(
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.info_outline, color: orange),
                      SizedBox(width: 8),
                      Text(
                        'Thông tin thử nghiệm',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  SizedBox(height: 10),
                  Text(
                    'Bước này hoàn thiện việc trao đổi thông tin phòng '
                    'và nhận UDP proxy. Nó chưa chuyển tiếp gói tin '
                    'Minecraft Bedrock. Phần Android VPN/raw UDP sẽ '
                    'được triển khai tiếp trong Kotlin.',
                    style: TextStyle(
                      color: muted,
                      height: 1.5,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}



class _MinecraftFeature extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _MinecraftFeature({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        children: [
          Icon(icon, color: orange, size: 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: muted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          const Icon(
            Icons.chevron_right,
            color: muted,
          ),
        ],
      ),
    );
  }
}

// ======================================================
// MESSAGES PAGE
// ======================================================

class MessagesPage extends StatelessWidget {
  const MessagesPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            sectionTitle(
              'Tin nhắn',
              subtitle: 'Trò chuyện với cộng đồng Omlet',
            ),

            const SizedBox(height: 25),

            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.chat_bubble_outline,
                      size: 65,
                      color: muted.withValues(alpha: 0.5),
                    ),
                    const SizedBox(height: 15),
                    const Text(
                      'Chưa có cuộc trò chuyện',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Tính năng nhắn tin sẽ được phát triển tiếp.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ======================================================
// PROFILE PAGE
// ======================================================

class ProfilePage extends StatelessWidget {
  final User user;

  const ProfilePage({
    super.key,
    required this.user,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(color: orange),
          );
        }

        if (snapshot.hasError) {
          return Center(
            child: Text('Lỗi tải hồ sơ: ${snapshot.error}'),
          );
        }

        final data = snapshot.data?.data();

        if (data == null) {
          return const Center(
            child: Text('Không tìm thấy hồ sơ người dùng.'),
          );
        }

        final username =
            data['username'] ?? user.displayName ?? 'Game thủ';

        final email = data['email'] ?? user.email ?? '';

        final avatar = data['avatar'] ?? '';

        final bio = data['bio'] ?? '';

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Hồ sơ của tôi',
                        style: TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () async {
                        await FirebaseAuth.instance.signOut();
                      },
                      icon: const Icon(Icons.logout),
                      tooltip: 'Đăng xuất',
                    ),
                  ],
                ),

                const SizedBox(height: 25),

                CircleAvatar(
                  radius: 52,
                  backgroundColor: orange.withValues(alpha: 0.2),
                  backgroundImage:
                      avatar.toString().isNotEmpty
                          ? NetworkImage(avatar.toString())
                          : null,
                  child: avatar.toString().isEmpty
                      ? const Icon(
                          Icons.person,
                          color: orange,
                          size: 55,
                        )
                      : null,
                ),

                const SizedBox(height: 15),

                Text(
                  username.toString(),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),

                const SizedBox(height: 5),

                Text(
                  email.toString(),
                  style: const TextStyle(color: muted),
                ),

                const SizedBox(height: 12),

                Text(
                  bio.toString().isEmpty
                      ? 'Chưa có tiểu sử'
                      : bio.toString(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: muted),
                ),

                const SizedBox(height: 22),

                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: orange,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => EditProfilePage(
                            user: user,
                            profile: data,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.edit),
                    label: const Text('Chỉnh sửa hồ sơ'),
                  ),
                ),

                const SizedBox(height: 25),

                appCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Thông tin tài khoản',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 18),
                      _ProfileInfoRow(
                        icon: Icons.person_outline,
                        title: 'Tên người dùng',
                        value: username.toString(),
                      ),
                      const Divider(height: 25),
                      _ProfileInfoRow(
                        icon: Icons.email_outlined,
                        title: 'Email',
                        value: email.toString(),
                      ),
                      const Divider(height: 25),
                      _ProfileInfoRow(
                        icon: Icons.info_outline,
                        title: 'Tiểu sử',
                        value: bio.toString().isEmpty
                            ? 'Chưa cập nhật'
                            : bio.toString(),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 15),

                AccountSecurityButton(user: user),

                const SizedBox(height: 20),

                const SizedBox(height: 20),

                const Text(
                  'OMLET REBORN',
                  style: TextStyle(
                    color: muted,
                    fontSize: 11,
                    letterSpacing: 2,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ProfileInfoRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String value;

  const _ProfileInfoRow({
    required this.icon,
    required this.title,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: orange),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: muted,
                  fontSize: 11,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}


// ======================================================
// EDIT PROFILE PAGE
// ======================================================

class EditProfilePage extends StatefulWidget {
  final User user;
  final Map<String, dynamic> profile;

  const EditProfilePage({
    super.key,
    required this.user,
    required this.profile,
  });

  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  final formKey = GlobalKey<FormState>();

  late final TextEditingController usernameController;
  late final TextEditingController bioController;
  late final TextEditingController avatarController;

  bool saving = false;

  @override
  void initState() {
    super.initState();

    usernameController = TextEditingController(
      text: widget.profile['username']?.toString() ??
          widget.user.displayName ??
          '',
    );

    bioController = TextEditingController(
      text: widget.profile['bio']?.toString() ?? '',
    );

    avatarController = TextEditingController(
      text: widget.profile['avatar']?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    usernameController.dispose();
    bioController.dispose();
    avatarController.dispose();
    super.dispose();
  }

  void showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  bool isValidImageUrl(String value) {
    if (value.isEmpty) return true;

    final uri = Uri.tryParse(value);

    return uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  Future<void> saveProfile() async {
    if (saving) return;
    if (!formKey.currentState!.validate()) return;

    setState(() => saving = true);

    try {
      final username = usernameController.text.trim();
      final bio = bioController.text.trim();
      final avatar = avatarController.text.trim();

      final user = widget.user;

      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .set({
        'uid': user.uid,
        'username': username,
        'email': user.email ?? '',
        'bio': bio,
        'avatar': avatar,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      await user.updateDisplayName(username);

      if (!mounted) return;

      showMessage('Đã cập nhật hồ sơ thành công!');
      Navigator.pop(context);
    } on FirebaseException catch (e) {
      showMessage(
        'Không thể lưu hồ sơ: ${e.message ?? e.code}',
      );
    } catch (e) {
      showMessage('Có lỗi xảy ra: $e');
    } finally {
      if (mounted) {
        setState(() => saving = false);
      }
    }
  }

  InputDecoration inputDecoration(
    String label,
    String hint,
    IconData icon,
  ) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: Icon(icon, color: orange),
      filled: true,
      fillColor: surface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide(
          color: Colors.white.withValues(alpha: 0.06),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: const BorderSide(color: orange),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final avatar = avatarController.text.trim();

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Chỉnh sửa hồ sơ',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: background,
      ),
      body: SafeArea(
        child: Form(
          key: formKey,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Center(
                child: CircleAvatar(
                  radius: 55,
                  backgroundColor: orange.withValues(alpha: 0.2),
                  backgroundImage: isValidImageUrl(avatar) &&
                          avatar.isNotEmpty
                      ? NetworkImage(avatar)
                      : null,
                  child: avatar.isEmpty || !isValidImageUrl(avatar)
                      ? const Icon(
                          Icons.person,
                          color: orange,
                          size: 55,
                        )
                      : null,
                ),
              ),

              const SizedBox(height: 25),

              const Text(
                'Tên người dùng',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 9),

              TextFormField(
                controller: usernameController,
                maxLength: 30,
                decoration: inputDecoration(
                  'Tên hiển thị',
                  'Nhập tên của bạn',
                  Icons.person_outline,
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Tên người dùng không được để trống';
                  }

                  if (value.trim().length < 2) {
                    return 'Tên phải có ít nhất 2 ký tự';
                  }

                  return null;
                },
              ),

              const SizedBox(height: 18),

              const Text(
                'Tiểu sử',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 9),

              TextFormField(
                controller: bioController,
                maxLength: 160,
                maxLines: 4,
                decoration: inputDecoration(
                  'Giới thiệu bản thân',
                  'Bạn muốn mọi người biết gì về mình?',
                  Icons.info_outline,
                ),
              ),

              const SizedBox(height: 18),

              const Text(
                'Ảnh đại diện',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),

              const SizedBox(height: 9),

              TextFormField(
                controller: avatarController,
                keyboardType: TextInputType.url,
                decoration: inputDecoration(
                  'Đường dẫn ảnh',
                  'https://example.com/avatar.jpg',
                  Icons.image_outlined,
                ).copyWith(
                  helperText: 'Nhập URL ảnh có thể truy cập công khai.',
                ),
                onChanged: (_) {
                  setState(() {});
                },
                validator: (value) {
                  if (!isValidImageUrl(value?.trim() ?? '')) {
                    return 'URL ảnh không hợp lệ. Hãy dùng http hoặc https.';
                  }
                  return null;
                },
              ),

              const SizedBox(height: 12),

              const Text(
                'Lưu ý: Hiện tại ứng dụng nhận ảnh qua đường dẫn URL. '
                'Chức năng tải ảnh trực tiếp từ điện thoại sẽ được tích hợp '
                'khi kết nối Firebase Storage.',
                style: TextStyle(
                  color: muted,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),

              const SizedBox(height: 28),

              SizedBox(
                height: 52,
                child: FilledButton.icon(
                  onPressed: saving ? null : saveProfile,
                  style: FilledButton.styleFrom(
                    backgroundColor: orange,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(15),
                    ),
                  ),
                  icon: saving
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(
                    saving ? 'ĐANG LƯU...' : 'LƯU THAY ĐỔI',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


// ======================================================
// ACCOUNT SECURITY PAGE
// ======================================================

class AccountSecurityPage extends StatefulWidget {
  final User user;

  const AccountSecurityPage({
    super.key,
    required this.user,
  });

  @override
  State<AccountSecurityPage> createState() =>
      _AccountSecurityPageState();
}

class _AccountSecurityPageState extends State<AccountSecurityPage> {
  final formKey = GlobalKey<FormState>();

  final currentPasswordController = TextEditingController();
  final newPasswordController = TextEditingController();
  final confirmPasswordController = TextEditingController();

  bool loading = false;
  bool hideCurrent = true;
  bool hideNew = true;
  bool hideConfirm = true;

  @override
  void dispose() {
    currentPasswordController.dispose();
    newPasswordController.dispose();
    confirmPasswordController.dispose();
    super.dispose();
  }

  void showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> changePassword() async {
    if (loading) return;
    if (!formKey.currentState!.validate()) return;

    final email = widget.user.email;

    if (email == null || email.isEmpty) {
      showMessage(
        'Tài khoản không sử dụng email/mật khẩu. '
        'Không thể đổi mật khẩu tại đây.',
      );
      return;
    }

    setState(() => loading = true);

    try {
      final credential = EmailAuthProvider.credential(
        email: email,
        password: currentPasswordController.text,
      );

      await widget.user.reauthenticateWithCredential(credential);

      await widget.user.updatePassword(
        newPasswordController.text,
      );

      if (!mounted) return;

      showMessage('Đổi mật khẩu thành công!');

      currentPasswordController.clear();
      newPasswordController.clear();
      confirmPasswordController.clear();

      Navigator.pop(context);
    } on FirebaseAuthException catch (e) {
      String message;

      switch (e.code) {
        case 'wrong-password':
        case 'invalid-credential':
          message = 'Mật khẩu hiện tại không chính xác.';
          break;
        case 'weak-password':
          message = 'Mật khẩu mới quá yếu.';
          break;
        case 'requires-recent-login':
          message = 'Phiên đăng nhập đã cũ. Hãy đăng nhập lại.';
          break;
        case 'network-request-failed':
          message = 'Không có kết nối mạng.';
          break;
        default:
          message = e.message ?? 'Không thể đổi mật khẩu.';
      }

      showMessage(message);
    } catch (e) {
      showMessage('Có lỗi xảy ra: $e');
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  Widget passwordField({
    required String label,
    required String hint,
    required TextEditingController controller,
    required bool hidden,
    required VoidCallback toggle,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      obscureText: hidden,
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        filled: true,
        fillColor: surface,
        prefixIcon: const Icon(
          Icons.lock_outline,
          color: orange,
        ),
        suffixIcon: IconButton(
          onPressed: toggle,
          icon: Icon(
            hidden ? Icons.visibility_off : Icons.visibility,
          ),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: const BorderSide(color: orange),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bảo mật tài khoản'),
        backgroundColor: background,
      ),
      body: SafeArea(
        child: Form(
          key: formKey,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Icon(
                Icons.shield_outlined,
                color: orange,
                size: 65,
              ),

              const SizedBox(height: 15),

              const Text(
                'Đổi mật khẩu',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const SizedBox(height: 8),

              const Text(
                'Hãy sử dụng mật khẩu mạnh để bảo vệ tài khoản Omlet Reborn.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: muted,
                  height: 1.5,
                ),
              ),

              const SizedBox(height: 30),

              passwordField(
                label: 'Mật khẩu hiện tại',
                hint: 'Nhập mật khẩu hiện tại',
                controller: currentPasswordController,
                hidden: hideCurrent,
                toggle: () {
                  setState(() => hideCurrent = !hideCurrent);
                },
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Hãy nhập mật khẩu hiện tại';
                  }
                  return null;
                },
              ),

              const SizedBox(height: 18),

              passwordField(
                label: 'Mật khẩu mới',
                hint: 'Ít nhất 6 ký tự',
                controller: newPasswordController,
                hidden: hideNew,
                toggle: () {
                  setState(() => hideNew = !hideNew);
                },
                validator: (value) {
                  if (value == null || value.length < 6) {
                    return 'Mật khẩu mới cần ít nhất 6 ký tự';
                  }
                  return null;
                },
              ),

              const SizedBox(height: 18),

              passwordField(
                label: 'Xác nhận mật khẩu mới',
                hint: 'Nhập lại mật khẩu mới',
                controller: confirmPasswordController,
                hidden: hideConfirm,
                toggle: () {
                  setState(() => hideConfirm = !hideConfirm);
                },
                validator: (value) {
                  if (value != newPasswordController.text) {
                    return 'Mật khẩu xác nhận không khớp';
                  }
                  return null;
                },
              ),

              const SizedBox(height: 28),

              SizedBox(
                height: 52,
                child: FilledButton(
                  onPressed: loading ? null : changePassword,
                  style: FilledButton.styleFrom(
                    backgroundColor: orange,
                    foregroundColor: Colors.white,
                  ),
                  child: loading
                      ? const CircularProgressIndicator(
                          color: Colors.white,
                        )
                      : const Text(
                          'CẬP NHẬT MẬT KHẨU',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ======================================================
// ACCOUNT SECURITY BUTTON
// ======================================================

class AccountSecurityButton extends StatelessWidget {
  final User user;

  const AccountSecurityButton({
    super.key,
    required this.user,
  });

  @override
  Widget build(BuildContext context) {
    return appCard(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(
          Icons.shield_outlined,
          color: orange,
          size: 28,
        ),
        title: const Text(
          'Bảo mật tài khoản',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: const Text(
          'Đổi mật khẩu đăng nhập',
          style: TextStyle(color: muted),
        ),
        trailing: const Icon(
          Icons.chevron_right,
          color: muted,
        ),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => AccountSecurityPage(user: user),
            ),
          );
        },
      ),
    );
  }
}

