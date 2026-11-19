import 'package:flutter/material.dart';
import 'package:storypals/core/pin_hasher.dart';
import 'package:storypals/data/models/child_profile.dart';

/// Asks for a child's 4-digit PIN (a convenience lock, not a security boundary).
Future<bool> showPinDialog(BuildContext context, ChildProfile child) async {
  final controller = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void submit() {
          if (PinHasher.verify(child.parentId, controller.text, child.pinHash)) {
            Navigator.of(context).pop(true);
          } else {
            setState(() {
              error = 'Hmm, that PIN is not right.';
              controller.clear();
            });
          }
        }

        return AlertDialog(
          title: Text('${child.avatar.emoji} ${child.nickname}, enter your PIN'),
          content: TextField(
            controller: controller,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            decoration: InputDecoration(labelText: '4-digit PIN', errorText: error),
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Go')),
          ],
        );
      },
    ),
  );
  controller.dispose();
  return ok ?? false;
}
