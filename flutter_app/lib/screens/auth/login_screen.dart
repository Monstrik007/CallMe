import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:local_auth/local_auth.dart';
import '../../providers/auth_provider.dart';
import '../../services/biometric_service.dart';
import 'register_screen.dart';
import '../../widgets/glass_container.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _biometricService = BiometricService();
  bool _isLoading = false;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  late AnimationController _animationController;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
    _checkBiometric();
    // Слушаем изменения в поле логина для показа кнопки биометрии
    _usernameController.addListener(() {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Обновляем состояние биометрии при появлении экрана
    _checkBiometric();
  }

  @override
  void dispose() {
    _animationController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _checkBiometric() async {
    try {
      final available = await _biometricService.isBiometricAvailable();
      final enabled = await _biometricService.isBiometricEnabled();
      print('LoginScreen: Биометрия доступна: $available, включена: $enabled');
      if (mounted) {
        setState(() {
          _biometricAvailable = available;
          _biometricEnabled = enabled;
        });
      }
    } catch (e) {
      print('Ошибка проверки биометрии: $e');
      if (mounted) {
        setState(() {
          _biometricAvailable = false;
          _biometricEnabled = false;
        });
      }
    }
  }

  Future<void> _handleBiometricLogin() async {
    setState(() => _isLoading = true);
    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final success = await authProvider.loginWithBiometric();
      
      if (mounted) {
        if (success) {
          Navigator.of(context).pushReplacementNamed('/contacts');
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Биометрическая аутентификация не удалась')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: ${e.toString()}')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  // Вход по логину + биометрии
  Future<void> _handleUsernameBiometricLogin() async {
    final username = _usernameController.text.trim();
    if (username.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введите имя пользователя')),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final success = await authProvider.loginWithUsernameAndBiometric(username);
      
      if (mounted) {
        if (success) {
          Navigator.of(context).pushReplacementNamed('/contacts');
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Биометрия не настроена для этого аккаунта. Войдите по паролю и включите биометрию в настройках.'),
              duration: Duration(seconds: 4),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: ${e.toString()}')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _showBiometricDialog(AuthProvider authProvider) async {
    final availableBiometrics = await _biometricService.getAvailableBiometrics();
    String biometricType = 'биометрию';
    
    if (availableBiometrics.contains(BiometricType.face)) {
      biometricType = 'Face ID';
    } else if (availableBiometrics.contains(BiometricType.fingerprint)) {
      biometricType = 'Touch ID';
    }

    if (!mounted) return;
    
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Включить быстрый вход?'),
        content: Text(
          'Вы можете использовать $biometricType для быстрого входа в аккаунт. '
          'Ваши данные будут безопасно сохранены на устройстве.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Пропустить'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Включить'),
          ),
        ],
      ),
    );

    if (result == true && mounted) {
      try {
        await authProvider.enableBiometric();
        // Обновляем состояние биометрии после успешного включения
        await _checkBiometric();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('$biometricType включен для быстрого входа'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка сохранения биометрии: ${e.toString()}'),
              backgroundColor: Colors.red,
              duration: const Duration(seconds: 4),
            ),
          );
        }
      }
    }

    if (mounted) {
      Navigator.of(context).pushReplacementNamed('/contacts');
    }
  }

  Future<void> _handleLogin() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      await authProvider.login(
        _usernameController.text.trim(),
        _passwordController.text,
      );
      
      if (mounted) {
        // Проверяем доступность биометрии и предлагаем включить
        final biometricAvailable = await authProvider.isBiometricAvailable();
        if (biometricAvailable) {
          final biometricEnabled = await authProvider.isBiometricEnabled();
          if (!biometricEnabled) {
            _showBiometricDialog(authProvider);
          } else {
            Navigator.of(context).pushReplacementNamed('/contacts');
          }
        } else {
          Navigator.of(context).pushReplacementNamed('/contacts');
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка входа: ${e.toString()}')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF020617),
              Color(0xFF111827),
              Color(0xFF1F2937),
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 600),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, child) {
                      return Opacity(
                        opacity: value,
                        child: Transform.translate(
                          offset: Offset(0, (1 - value) * 20),
                          child: child,
                        ),
                      );
                    },
                    child: Column(
                      children: [
                        const SizedBox(height: 40),
                        AnimatedBuilder(
                          animation: _animationController,
                          builder: (context, child) {
                            // Плавная зацикленная анимация (0.0 -> 1.0)
                            final value = _animationController.value;
                            
                            // Позиция освещения слева направо (от -2.0 до 2.0 для плавного перехода)
                            final lightPosition = (value * 4.0) - 2.0;
                            
                            // Интенсивность освещения (синусоида для плавности)
                            final lightIntensity = (1.0 - ((value - 0.5).abs() * 2.0)).clamp(0.0, 1.0);
                            
                            // Эффект переливания (легкое изменение цвета)
                            final shimmer = 0.7 + (value * 0.3);
                            
                            // Нормализуем позицию для stops (от 0.0 до 1.0)
                            final normalizedPosition = (lightPosition + 2.0) / 4.0;
                            
                            return ShaderMask(
                              shaderCallback: (bounds) {
                                // Градиент с эффектом освещения слева направо
                                return LinearGradient(
                                  begin: Alignment(lightPosition - 0.5, 0),
                                  end: Alignment(lightPosition + 0.5, 0),
                                  colors: [
                                    // Темная часть слева (неосвещенная)
                                    const Color(0xFF4F46E5).withOpacity(0.5 * shimmer),
                                    // Переход к освещенной части
                                    Color.lerp(
                                      const Color(0xFF4F46E5),
                                      const Color(0xFF06B6D4),
                                      lightIntensity * 0.6,
                                    )!.withOpacity(0.6 + (lightIntensity * 0.3)),
                                    // Яркая часть (освещенная) - движется слева направо
                                    Color.lerp(
                                      const Color(0xFF06B6D4),
                                      Colors.white,
                                      lightIntensity * 0.7,
                                    )!.withOpacity(0.95 + (lightIntensity * 0.05)),
                                    // Переход от освещенной части
                                    Color.lerp(
                                      const Color(0xFF4F46E5),
                                      const Color(0xFF06B6D4),
                                      lightIntensity * 0.6,
                                    )!.withOpacity(0.6 + (lightIntensity * 0.3)),
                                    // Темная часть справа (неосвещенная)
                                    const Color(0xFF4F46E5).withOpacity(0.5 * shimmer),
                                  ],
                                  stops: [
                                    0.0,
                                    (normalizedPosition - 0.15).clamp(0.0, 1.0),
                                    normalizedPosition.clamp(0.0, 1.0),
                                    (normalizedPosition + 0.15).clamp(0.0, 1.0),
                                    1.0,
                                  ],
                                ).createShader(bounds);
                              },
                              child: const Text(
                                'CallMe',
                                style: TextStyle(
                                  fontSize: 52,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 2.5,
                                  color: Colors.white,
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Современный мессенджер с голосом и видео',
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.7),
                            fontSize: 14,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 32),
                  GlassContainer(
                    margin: EdgeInsets.only(
                      top: size.height * 0.02,
                    ),
                    padding: const EdgeInsets.all(20),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Вход',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Продолжить, используя своё имя пользователя',
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.7),
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  controller: _usernameController,
                                  decoration: const InputDecoration(
                                    labelText: 'Имя пользователя',
                                    prefixIcon: Icon(Icons.person),
                                  ),
                                  validator: (value) {
                                    if (value == null || value.isEmpty) {
                                      return 'Введите имя пользователя';
                                    }
                                    return null;
                                  },
                                ),
                              ),
                              if (_biometricAvailable && _usernameController.text.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(left: 8, top: 8),
                                  child: IconButton(
                                    icon: const Icon(Icons.fingerprint),
                                    onPressed: _isLoading ? null : _handleUsernameBiometricLogin,
                                    tooltip: 'Войти по биометрии',
                                    style: IconButton.styleFrom(
                                      backgroundColor: Colors.white.withOpacity(0.1),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _passwordController,
                            decoration: const InputDecoration(
                              labelText: 'Пароль',
                              prefixIcon: Icon(Icons.lock),
                            ),
                            obscureText: true,
                            validator: (value) {
                              if (value == null || value.isEmpty) {
                                return 'Введите пароль';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 24),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: _isLoading ? null : _handleLogin,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                child: _isLoading
                                    ? const SizedBox(
                                        height: 20,
                                        width: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          valueColor: AlwaysStoppedAnimation(Colors.white),
                                        ),
                                      )
                                    : const Text('Войти'),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: () {
                              Navigator.of(context).push(
                                PageRouteBuilder(
                                  pageBuilder: (_, __, ___) => const RegisterScreen(),
                                  transitionsBuilder: (context, animation, secondaryAnimation, child) {
                                    final offsetTween = Tween<Offset>(
                                      begin: const Offset(0, 0.1),
                                      end: Offset.zero,
                                    );
                                    return FadeTransition(
                                      opacity: animation,
                                      child: SlideTransition(
                                        position: offsetTween.animate(
                                          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
                                        ),
                                        child: child,
                                      ),
                                    );
                                  },
                                ),
                              );
                            },
                            child: const Text('Нет аккаунта? Зарегистрироваться'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

