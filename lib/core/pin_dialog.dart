import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bookfort/core/keyboard_utils.dart';
import 'package:bookfort/core/pin_hasher.dart';
import 'package:bookfort/data/models/child_profile.dart';

/// Asks for a child's 4-digit PIN (a convenience lock, not a security boundary).
Future<bool> showPinDialog(BuildContext context, ChildProfile child) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => _PinDialog(child: child),
  );
  return ok ?? false;
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.child});
  final ChildProfile child;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (PinHasher.verify(
      widget.child.parentId,
      _controller.text,
      widget.child.pinHash,
    )) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _error = 'Hmm, that PIN is not right.';
        _controller.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        '${widget.child.avatar.emoji} ${widget.child.nickname}, enter your PIN',
      ),
      content: TextField(
        controller: _controller,
        autofocus: shouldAutofocusDigitField(context),
        obscureText: true,
        keyboardType: digitKeyboardType(context),
        textInputAction: TextInputAction.done,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        maxLength: 4,
        decoration: InputDecoration(
          labelText: '4-digit PIN',
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Go')),
      ],
    );
  }
}
