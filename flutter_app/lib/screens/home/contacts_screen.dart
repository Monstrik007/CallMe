import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:local_auth/local_auth.dart';
import 'package:uuid/uuid.dart';
import '../../providers/auth_provider.dart';
import '../../services/contacts_service.dart';
import '../../services/websocket_service.dart';
import '../../services/biometric_service.dart';
import '../call/incoming_call_screen.dart';
import '../call/outgoing_call_screen.dart';
import '../call/call_screen.dart';
import '../settings/profile_settings_screen.dart';
import '../../widgets/glass_container.dart';

class ContactsScreen extends StatefulWidget {
  const ContactsScreen({super.key});

  @override
  State<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State<ContactsScreen> {
  final ContactsService _contactsService = ContactsService();
  final BiometricService _biometricService = BiometricService();
  WebSocketService? _wsService;
  List<Map<String, dynamic>> _contacts = [];
  List<Map<String, dynamic>> _incomingRequests = [];
  List<Map<String, dynamic>> _outgoingRequests = [];
  bool _isLoading = true;
  final TextEditingController _usernameController = TextEditingController();
  StreamSubscription? _wsSubscription;
  bool _wsInitialized = false;
  bool _isDialogOpen = false;

  @override
  void initState() {
    super.initState();
    _loadContacts();
  }
  
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_wsInitialized) {
      _wsService = Provider.of<WebSocketService>(context, listen: false);
      _connectWebSocket();
      _wsInitialized = true;
    }
  }

  Future<void> _connectWebSocket() async {
    try {
      print('ContactsScreen: Connecting to WebSocket...');
      
      // Cancel existing subscription before reconnecting
      await _wsSubscription?.cancel();
      _wsSubscription = null;
      
      await _wsService!.connect();
      print('ContactsScreen: WebSocket connected successfully');
      
      // Listen for incoming calls and friend request notifications
      _wsSubscription = _wsService!.messageStream.listen((message) {
        print('ContactsScreen: Received message: ${message['type']}');
        
        if (message['type'] == 'call_offer') {
          final fromUserId = message['from_user_id'];
          final callId = message['call_id'];
          print('ContactsScreen: Incoming call from user $fromUserId, call_id: $callId');
          
          // Find contact by user_id
          try {
            final contact = _contacts.firstWhere(
              (c) => c['id'] == fromUserId,
            );
            
            print('ContactsScreen: Found contact: ${contact['username']}, hasAvatar: ${contact['avatar_url'] != null && contact['avatar_url'].toString().isNotEmpty}');
            if (mounted) {
              // Show incoming call screen with accept/reject buttons
              final offer = message['offer'];
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => IncomingCallScreen(
                    contactId: fromUserId,
                    contactUsername: contact['username'] ?? 'Unknown',
                    contactAvatarUrl: contact['avatar_url'],
                    callId: callId,
                    offer: offer ?? {},
                  ),
                ),
              );
            }
          } catch (e) {
            print('ContactsScreen: Contact not found for user $fromUserId: $e');
            print('ContactsScreen: Available contacts: ${_contacts.map((c) => c['id']).toList()}');
          }
        } else if (message['type'] == 'friend_request_received') {
          // Новая входящая заявка в друзья
          print('ContactsScreen: New friend request received from user ${message['from_user_id']}');
          print('ContactsScreen: Full message: $message');
          if (mounted) {
            // Обновляем списки и ждем завершения
            _loadContacts().then((_) {
              if (mounted) {
                setState(() {}); // Принудительно обновляем UI
                // Если диалог открыт, пересоздаем его с новыми данными
                if (_isDialogOpen) {
                  Navigator.of(context).pop();
                  _isDialogOpen = false;
                  Future.delayed(const Duration(milliseconds: 200), () {
                    if (mounted) {
                      _showFriendRequestsDialog();
                    }
                  });
                }
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Новая заявка в друзья от ${message['from_username']}'),
                    action: SnackBarAction(
                      label: 'Открыть',
                      onPressed: () => _showFriendRequestsDialog(),
                    ),
                    duration: const Duration(seconds: 4),
                  ),
                );
              }
            });
          }
        } else if (message['type'] == 'friend_request_accepted') {
          // Заявка принята - обновляем списки контактов и заявок
          print('ContactsScreen: Friend request accepted by user ${message['from_user_id']}');
          print('ContactsScreen: Full message: $message');
          if (mounted) {
            // Обновляем все списки - контакты, входящие и исходящие заявки
            _loadContacts().then((_) {
              if (mounted) {
                // Дополнительно обновляем UI
                setState(() {
                  // Принудительно обновляем состояние
                });
                print('ContactsScreen: Contacts reloaded after friend request accepted');
                print('ContactsScreen: Current contacts count: ${_contacts.length}');
                // Если диалог открыт, пересоздаем его с новыми данными
                if (_isDialogOpen) {
                  Navigator.of(context).pop();
                  _isDialogOpen = false;
                  Future.delayed(const Duration(milliseconds: 200), () {
                    if (mounted) {
                      _showFriendRequestsDialog();
                    }
                  });
                }
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('${message['from_username']} принял(а) вашу заявку в друзья'),
                    duration: const Duration(seconds: 3),
                  ),
                );
              }
            }).catchError((error) {
              print('ContactsScreen: Error reloading contacts after friend request accepted: $error');
            });
          }
        } else if (message['type'] == 'friend_request_rejected') {
          // Заявка отклонена - обновляем списки
          print('ContactsScreen: Friend request rejected by user ${message['from_user_id']}');
          if (mounted) {
            // Обновляем списки и ждем завершения
            _loadContacts().then((_) {
              if (mounted) {
                setState(() {}); // Принудительно обновляем UI
                // Если диалог открыт, пересоздаем его с новыми данными
                if (_isDialogOpen) {
                  Navigator.of(context).pop();
                  _isDialogOpen = false;
                  Future.delayed(const Duration(milliseconds: 200), () {
                    if (mounted) {
                      _showFriendRequestsDialog();
                    }
                  });
                }
              }
            });
          }
        } else if (message['type'] == 'friend_request_cancelled') {
          // Заявка отменена - обновляем списки
          print('ContactsScreen: Friend request cancelled by user ${message['from_user_id']}');
          if (mounted) {
            // Обновляем списки и ждем завершения
            _loadContacts().then((_) {
              if (mounted) {
                setState(() {}); // Принудительно обновляем UI
                // Если диалог открыт, пересоздаем его с новыми данными
                if (_isDialogOpen) {
                  Navigator.of(context).pop();
                  _isDialogOpen = false;
                  Future.delayed(const Duration(milliseconds: 200), () {
                    if (mounted) {
                      _showFriendRequestsDialog();
                    }
                  });
                }
              }
            });
          }
        } else if (message['type'] == 'contact_deleted') {
          // Контакт удален - обновляем списки
          print('ContactsScreen: Contact deleted by user ${message['from_user_id']}');
          print('ContactsScreen: Full message: $message');
          if (mounted) {
            // Обновляем списки и ждем завершения
            _loadContacts().then((_) {
              if (mounted) {
                setState(() {}); // Принудительно обновляем UI
                print('ContactsScreen: Contacts reloaded after contact deleted');
                print('ContactsScreen: Current contacts count: ${_contacts.length}');
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('${message['from_username']} удалил(а) вас из друзей'),
                    duration: const Duration(seconds: 3),
                  ),
                );
              }
            }).catchError((error) {
              print('ContactsScreen: Error reloading contacts after contact deleted: $error');
            });
          }
        }
      });
      print('ContactsScreen: WebSocket listener set up');
    } catch (e) {
      print('ContactsScreen: WebSocket connection error: $e');
      // Try to reconnect after a delay
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted && _wsService != null) {
          print('ContactsScreen: Attempting to reconnect WebSocket...');
          _connectWebSocket();
        }
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка подключения WebSocket: $e')),
        );
      }
    }
  }

  Future<void> _loadContacts() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    try {
      final contacts = await _contactsService.getContacts();
      final incoming = await _contactsService.getIncomingRequests();
      final outgoing = await _contactsService.getOutgoingRequests();
      if (mounted) {
        setState(() {
          _contacts = contacts;
          _incomingRequests = incoming;
          _outgoingRequests = outgoing;
          _isLoading = false;
        });
        print('ContactsScreen: Contacts loaded - contacts: ${contacts.length}, incoming: ${incoming.length}, outgoing: ${outgoing.length}');
        for (var contact in contacts) {
          print('ContactsScreen: Contact ${contact['username']} - avatar_url: ${contact['avatar_url']}');
        }
      }
    } catch (e) {
      print('ContactsScreen: Error loading contacts: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки контактов: $e')),
        );
      }
    }
  }
  
  Future<void> _acceptRequest(int requestId) async {
    try {
      await _contactsService.acceptFriendRequest(requestId);
      await _loadContacts(); // Автоматически обновляем списки
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Запрос принят')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e')),
        );
      }
    }
  }
  
  Future<void> _rejectRequest(int requestId) async {
    try {
      await _contactsService.rejectFriendRequest(requestId);
      await _loadContacts(); // Автоматически обновляем списки
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Запрос отклонен')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e')),
        );
      }
    }
  }

  Future<void> _addContact() async {
    final username = _usernameController.text.trim();
    if (username.isEmpty) return;

    try {
      await _contactsService.addContact(username);
      _usernameController.clear();
      Navigator.of(context).pop();
      // Автоматически обновляем списки
      await _loadContacts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Запрос на дружбу отправлен')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e')),
        );
      }
    }
  }
  
  Future<void> _cancelRequest(int requestId) async {
    try {
      await _contactsService.cancelFriendRequest(requestId);
      await _loadContacts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Запрос отменен')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e')),
        );
      }
    }
  }
  
  Future<void> _deleteContact(int contactId, String username) async {
    try {
      // Удаляем локально для мгновенной обратной связи
      setState(() {
        _contacts.removeWhere((contact) => contact['id'] == contactId);
      });
      
      await _contactsService.deleteContact(contactId);
      
      // WebSocket уведомление обновит список автоматически для обоих пользователей
      // Но обновим и здесь для надежности
      await _loadContacts();
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$username удален из друзей')),
        );
      }
    } catch (e) {
      // В случае ошибки обновляем список из сервера
      await _loadContacts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка удаления: $e')),
        );
      }
    }
  }

  void _showFriendRequestsDialog() {
    _isDialogOpen = true;
    showDialog(
      context: context,
      builder: (context) => _FriendRequestsDialog(
        key: ValueKey('${_incomingRequests.length}_${_outgoingRequests.length}'), // Ключ для пересоздания при изменении данных
        incomingRequests: _incomingRequests,
        outgoingRequests: _outgoingRequests,
        onAccept: (id) {
          _isDialogOpen = false;
          Navigator.of(context).pop();
          _acceptRequest(id);
        },
        onReject: (id) {
          _isDialogOpen = false;
          Navigator.of(context).pop();
          _rejectRequest(id);
        },
        onCancel: (id) {
          _isDialogOpen = false;
          Navigator.of(context).pop();
          _cancelRequest(id);
        },
        onRefresh: () => _loadContacts(),
      ),
    ).then((_) {
      _isDialogOpen = false;
    });
  }

  void _showAddContactDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Добавить контакт'),
        content: TextField(
          controller: _usernameController,
          decoration: const InputDecoration(
            labelText: 'Имя пользователя',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: _addContact,
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
  }

  Future<void> _showSettingsMenu() async {
    if (!mounted) return;

    final result = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        decoration: BoxDecoration(
          color: const Color(0xFF1F2937),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.person),
              title: const Text('Профиль'),
              onTap: () => Navigator.pop(context, 'profile'),
            ),
            FutureBuilder<bool>(
              future: _biometricService.isBiometricAvailable(),
              builder: (context, snapshot) {
                if (snapshot.data == true) {
                  return ListTile(
                    leading: const Icon(Icons.fingerprint),
                    title: const Text('Биометрия'),
                    onTap: () => Navigator.pop(context, 'biometric'),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.close),
              title: const Text('Закрыть'),
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );

    if (result == 'profile' && mounted) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const ProfileSettingsScreen(),
        ),
      );
    } else if (result == 'biometric' && mounted) {
      _handleBiometricSettings();
    }
  }

  Future<void> _handleBiometricSettings() async {
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final biometricAvailable = await authProvider.isBiometricAvailable();
    
    if (!biometricAvailable) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Биометрия недоступна на этом устройстве')),
        );
      }
      return;
    }

    final biometricEnabled = await authProvider.isBiometricEnabled();
    final availableBiometrics = await _biometricService.getAvailableBiometrics();
    String biometricType = 'биометрию';
    
    if (availableBiometrics.contains(BiometricType.face)) {
      biometricType = 'Face ID';
    } else if (availableBiometrics.contains(BiometricType.fingerprint)) {
      biometricType = 'Touch ID';
    }

    if (!mounted) return;

    if (biometricEnabled) {
      // Отключить биометрию
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Отключить биометрию?'),
          content: Text('Вы уверены, что хотите отключить $biometricType?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Отмена'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Отключить'),
            ),
          ],
        ),
      );

      if (confirm == true && mounted) {
        try {
          await authProvider.disableBiometric();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('$biometricType отключен')),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Ошибка: ${e.toString()}')),
            );
          }
        }
      }
    } else {
      // Включить биометрию
      try {
        await authProvider.enableBiometric();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$biometricType включен для быстрого входа')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ошибка: ${e.toString()}')),
          );
        }
      }
    }
  }

  ImageProvider _getAvatarImage(String? avatarUrl) {
    if (avatarUrl == null || avatarUrl.isEmpty) {
      return const NetworkImage('');
    }
    if (avatarUrl.startsWith('data:image')) {
      try {
        final base64String = avatarUrl.split(',')[1];
        final bytes = base64Decode(base64String);
        return MemoryImage(Uint8List.fromList(bytes));
      } catch (e) {
        print('Error decoding base64 image: $e');
        return const NetworkImage('');
      }
    } else {
      return NetworkImage(avatarUrl);
    }
  }

  Widget _buildContactAvatar(String? avatarUrl, String username) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: (avatarUrl == null || avatarUrl.isEmpty)
            ? const LinearGradient(
                colors: [Color(0xFF4F46E5), Color(0xFF06B6D4)],
              )
            : null,
        image: (avatarUrl != null && avatarUrl.isNotEmpty)
            ? DecorationImage(
                image: _getAvatarImage(avatarUrl),
                fit: BoxFit.cover,
                onError: (exception, stackTrace) {
                  // Ignore error, will show initial
                },
              )
            : null,
      ),
      child: (avatarUrl == null || avatarUrl.isEmpty)
          ? Center(
              child: Text(
                username.isNotEmpty ? username[0].toUpperCase() : '?',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          : null,
    );
  }

  void _startCall(Map<String, dynamic> contact) {
    // Only allow calls to accepted friends
    if (contact['is_accepted'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Можно звонить только принятым друзьям')),
      );
      return;
    }
    
    print('ContactsScreen: Starting call to ${contact['username']}, hasAvatar: ${contact['avatar_url'] != null && contact['avatar_url'].toString().isNotEmpty}');
    
    // Generate call_id
    final callId = const Uuid().v4();
    
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => OutgoingCallScreen(
          contactId: contact['id'],
          contactUsername: contact['username'],
          contactAvatarUrl: contact['avatar_url'],
          callId: callId,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _wsSubscription?.cancel();
    _usernameController.dispose();
    // Don't dispose WebSocketService - it's shared across screens
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    final currentUser = authProvider.user;
    final username = currentUser?['username'] ?? 'Пользователь';
    
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        automaticallyImplyLeading: false, // Убираем автоматическую кнопку "назад"
        title: ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            colors: [Color(0xFF4F46E5), Color(0xFF06B6D4)],
          ).createShader(bounds),
          child: Text(
            username,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
              color: Colors.white,
            ),
          ),
        ),
        actions: [
          Stack(
            children: [
              IconButton(
                icon: const Icon(Icons.notifications_outlined),
                onPressed: _showFriendRequestsDialog,
                tooltip: 'Запросы на дружбу',
              ),
              if (_incomingRequests.isNotEmpty)
                Positioned(
                  right: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(
                      color: Colors.redAccent,
                      shape: BoxShape.circle,
                    ),
                    constraints: const BoxConstraints(
                      minWidth: 16,
                      minHeight: 16,
                    ),
                    child: Text(
                      '${_incomingRequests.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.person_add_alt_1_rounded),
            onPressed: _showAddContactDialog,
            tooltip: 'Добавить контакт',
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: _showSettingsMenu,
            tooltip: 'Настройки',
          ),
          IconButton(
            icon: const Icon(Icons.logout_rounded),
            onPressed: () async {
              final authProvider = Provider.of<AuthProvider>(context, listen: false);
              await authProvider.logout();
              if (mounted) {
                Navigator.of(context).pushReplacementNamed('/login');
              }
            },
            tooltip: 'Выйти',
          ),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF020617),
              Color(0xFF0B1120),
              Color(0xFF111827),
            ],
          ),
        ),
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _contacts.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.contacts, size: 72, color: Colors.grey),
                        const SizedBox(height: 16),
                        const Text(
                          'Нет контактов',
                          style: TextStyle(fontSize: 18, color: Colors.white70),
                        ),
                        const SizedBox(height: 8),
                        ElevatedButton.icon(
                          onPressed: _showAddContactDialog,
                          icon: const Icon(Icons.person_add),
                          label: const Text('Добавить контакт'),
                        ),
                      ],
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: _loadContacts,
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 100, 16, 24),
                      itemCount: _contacts.length,
                      itemBuilder: (context, index) {
                        final contact = _contacts[index];
                        final username = contact['username'] as String;
                        final email = contact['email'] as String;
                        final isAccepted = contact['is_accepted'] == true;
                        final contactId = contact['id'] as int;

                        final contactWidget = GlassContainer(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                          child: Row(
                            children: [
                              _buildContactAvatar(contact['avatar_url'], username),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      username,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      email,
                                      style: TextStyle(
                                        color: Colors.white.withOpacity(0.7),
                                        fontSize: 13,
                                      ),
                                    ),
                                    if (!isAccepted)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          'Ожидает подтверждения',
                                          style: TextStyle(
                                            color: Colors.amberAccent.withOpacity(0.9),
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                icon: const Icon(Icons.phone_rounded),
                                color: isAccepted ? const Color(0xFF22C55E) : Colors.grey,
                                onPressed: () => _startCall(contact),
                                tooltip: isAccepted ? 'Позвонить' : 'Можно звонить только принятым друзьям',
                              ),
                            ],
                          ),
                        );
                        
                        // Обертываем в Dismissible только для принятых друзей
                        if (isAccepted) {
                          return Dismissible(
                            key: Key('contact_$contactId'),
                            direction: DismissDirection.endToStart, // Свайп влево
                            background: Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                color: Colors.red,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              alignment: Alignment.centerRight,
                              padding: const EdgeInsets.only(right: 20),
                              child: const Icon(
                                Icons.delete,
                                color: Colors.white,
                                size: 32,
                              ),
                            ),
                            confirmDismiss: (direction) async {
                              // Показываем диалог подтверждения
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('Удалить друга?'),
                                  content: Text('Вы уверены, что хотите удалить $username из друзей? Это действие нельзя отменить.'),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.of(context).pop(false),
                                      child: const Text('Отмена'),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.of(context).pop(true),
                                      style: TextButton.styleFrom(foregroundColor: Colors.red),
                                      child: const Text('Удалить'),
                                    ),
                                  ],
                                ),
                              );
                              return confirmed ?? false;
                            },
                            onDismissed: (direction) {
                              _deleteContact(contactId, username);
                            },
                            child: contactWidget,
                          );
                        } else {
                          return contactWidget;
                        }
                      },
                    ),
                  ),
      ),
    );
  }
}

class _FriendRequestsDialog extends StatefulWidget {
  final List<Map<String, dynamic>> incomingRequests;
  final List<Map<String, dynamic>> outgoingRequests;
  final Function(int) onAccept;
  final Function(int) onReject;
  final Function(int) onCancel;
  final VoidCallback onRefresh;

  const _FriendRequestsDialog({
    super.key,
    required this.incomingRequests,
    required this.outgoingRequests,
    required this.onAccept,
    required this.onReject,
    required this.onCancel,
    required this.onRefresh,
  });

  @override
  State<_FriendRequestsDialog> createState() => _FriendRequestsDialogState();
}

class _FriendRequestsDialogState extends State<_FriendRequestsDialog> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late List<Map<String, dynamic>> _incomingRequests;
  late List<Map<String, dynamic>> _outgoingRequests;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _incomingRequests = List.from(widget.incomingRequests);
    _outgoingRequests = List.from(widget.outgoingRequests);
  }

  @override
  void didUpdateWidget(_FriendRequestsDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Обновляем списки при изменении данных в виджете
    if (_listChanged(oldWidget.incomingRequests, widget.incomingRequests) ||
        _listChanged(oldWidget.outgoingRequests, widget.outgoingRequests)) {
      setState(() {
        _incomingRequests = List.from(widget.incomingRequests);
        _outgoingRequests = List.from(widget.outgoingRequests);
      });
    }
  }
  
  bool _listChanged(List<Map<String, dynamic>> oldList, List<Map<String, dynamic>> newList) {
    if (oldList.length != newList.length) return true;
    for (int i = 0; i < oldList.length; i++) {
      if (oldList[i]['id'] != newList[i]['id']) return true;
    }
    return false;
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Запросы на дружбу'),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(
          children: [
            TabBar(
              controller: _tabController,
              tabs: [
                Tab(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Входящие'),
                      if (_incomingRequests.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(left: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: const BoxDecoration(
                            color: Colors.red,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            '${_incomingRequests.length}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Tab(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Исходящие'),
                      if (_outgoingRequests.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(left: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: const BoxDecoration(
                            color: Colors.blue,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            '${_outgoingRequests.length}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  // Входящие запросы
                  _incomingRequests.isEmpty
                      ? const Center(child: Text('Нет входящих запросов'))
                      : ListView.builder(
                          itemCount: _incomingRequests.length,
                          itemBuilder: (context, index) {
                            final request = _incomingRequests[index];
                            return ListTile(
                              leading: CircleAvatar(
                                child: Text(request['username'][0].toUpperCase()),
                              ),
                              title: Text(request['username']),
                              subtitle: Text(request['email']),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.check, color: Colors.green),
                                    onPressed: () => widget.onAccept(request['id']),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.close, color: Colors.red),
                                    onPressed: () => widget.onReject(request['id']),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                  // Исходящие запросы
                  _outgoingRequests.isEmpty
                      ? const Center(child: Text('Нет исходящих запросов'))
                      : ListView.builder(
                          itemCount: _outgoingRequests.length,
                          itemBuilder: (context, index) {
                            final request = _outgoingRequests[index];
                            return ListTile(
                              leading: CircleAvatar(
                                child: Text(request['username'][0].toUpperCase()),
                              ),
                              title: Text(request['username']),
                              subtitle: Text(request['email']),
                              trailing: IconButton(
                                icon: const Icon(Icons.delete, color: Colors.red),
                                onPressed: () => widget.onCancel(request['id']),
                                tooltip: 'Отменить запрос',
                              ),
                            );
                          },
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

