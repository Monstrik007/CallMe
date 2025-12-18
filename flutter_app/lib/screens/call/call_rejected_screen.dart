import 'package:flutter/material.dart';
import '../call/call_screen.dart';

class CallRejectedScreen extends StatelessWidget {
  final int contactId;
  final String contactUsername;

  const CallRejectedScreen({
    super.key,
    required this.contactId,
    required this.contactUsername,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black87,
      body: SafeArea(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              Icons.phone_disabled,
              size: 80,
              color: Colors.orange,
            ),
            const SizedBox(height: 30),
            Text(
              contactUsername,
              style: const TextStyle(
                fontSize: 28,
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Абонент занят',
              style: TextStyle(
                fontSize: 18,
                color: Colors.white70,
              ),
            ),
            const Spacer(),
            // Action buttons
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                // Cancel button
                FloatingActionButton(
                  onPressed: () => Navigator.of(context).pop(),
                  backgroundColor: Colors.grey[800],
                  child: const Icon(Icons.close, color: Colors.white),
                ),
                // Redial button
                FloatingActionButton(
                  onPressed: () {
                    Navigator.of(context).pop(); // Close this screen
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => CallScreen(
                          contactId: contactId,
                          contactUsername: contactUsername,
                          isInitiator: true,
                        ),
                      ),
                    );
                  },
                  backgroundColor: Colors.green,
                  child: const Icon(Icons.call, color: Colors.white),
                ),
              ],
            ),
            const SizedBox(height: 50),
          ],
        ),
      ),
    );
  }
}

