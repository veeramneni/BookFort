import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bookfort/core/keyboard_utils.dart';
import 'package:bookfort/core/parental_gate.dart';

/// Prompts the user with a math challenge before allowing adult-only actions
/// (exiting Kid Mode, managing child profiles, opening external links).
Future<bool> showParentalGateDialog(
  BuildContext context, {
  String reason = 'Ask a parent to solve this to continue:',
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _ParentalGateDialog(reason: reason),
  );
  return result ?? false;
}

class _ParentalGateDialog extends StatefulWidget {
  const _ParentalGateDialog({required this.reason});

  final String reason;

  @override
  State<_ParentalGateDialog> createState() => _ParentalGateDialogState();
}

class _ParentalGateDialogState extends State<_ParentalGateDialog> {
  final _controller = TextEditingController();
  late ParentalGateChallenge _challenge = ParentalGateChallenge.generate();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_challenge.verify(_controller.text)) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _error = 'Not quite — try a new one.';
        _controller.clear();
        _challenge = ParentalGateChallenge.generate();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Grown-up Check'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.reason),
          const SizedBox(height: 12),
          Text(
            _challenge.prompt,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            keyboardType: digitKeyboardType(context),
            textInputAction: TextInputAction.done,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            autofocus: shouldAutofocusDigitField(context),
            decoration: InputDecoration(
              labelText: 'Answer',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Unlock')),
      ],
    );
  }
}
