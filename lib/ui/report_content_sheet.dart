import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/services/app_info_service.dart';
import 'package:bookfort/services/content_report_service.dart';
import 'package:bookfort/ui/components.dart';

/// Opens the in-app modal sheet allowing users to report offensive or
/// inappropriate AI-generated output without leaving BookFort.
Future<bool> showReportContentSheet(
  BuildContext context, {
  required ReportedContentType contentType,
  String? bookId,
  String? targetId,
  String? outputExcerpt,
}) async {
  final submitted = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ReportContentSheet(
      contentType: contentType,
      bookId: bookId,
      targetId: targetId,
      outputExcerpt: outputExcerpt,
    ),
  );
  if (submitted == true && context.mounted) {
    showSpToast(
      context,
      'Thanks for reporting. Our team will review this content.',
      icon: Icons.verified_user_outlined,
    );
    return true;
  }
  return false;
}

class _ReportContentSheet extends ConsumerStatefulWidget {
  const _ReportContentSheet({
    required this.contentType,
    this.bookId,
    this.targetId,
    this.outputExcerpt,
  });

  final ReportedContentType contentType;
  final String? bookId;
  final String? targetId;
  final String? outputExcerpt;

  @override
  ConsumerState<_ReportContentSheet> createState() =>
      _ReportContentSheetState();
}

class _ReportContentSheetState extends ConsumerState<_ReportContentSheet> {
  final _detailsController = TextEditingController();
  ContentReportReason _reason = ContentReportReason.inappropriate;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _detailsController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });

    AppVersionInfo versionInfo;
    try {
      versionInfo = await ref.read(appVersionProvider.future);
    } catch (_) {
      versionInfo = AppVersionInfo(
        appName: 'BookFort',
        version: '1.0.0',
        buildNumber: '1',
        platform: currentPlatformLabel(),
      );
    }

    final err = await ref
        .read(contentReportServiceProvider)
        .submit(
          contentType: widget.contentType,
          reason: _reason,
          bookId: widget.bookId,
          targetId: widget.targetId,
          outputExcerpt: widget.outputExcerpt,
          details: _detailsController.text.trim(),
          appVersion: versionInfo.compactVersion,
          platform: versionInfo.platform,
        );

    if (!mounted) return;
    if (err != null) {
      setState(() {
        _submitting = false;
        _error = err;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Report content', style: t.headlineSmall),
                          const SizedBox(height: 2),
                          Text(
                            'Flag this ${widget.contentType.label.toLowerCase()} for safety review.',
                            style: t.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _submitting
                          ? null
                          : () => Navigator.of(context).pop(false),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('What’s wrong with this output?', style: t.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final reason in ContentReportReason.values)
                      ChoiceChip(
                        label: Text('${reason.emoji} ${reason.label}'),
                        selected: _reason == reason,
                        onSelected: _submitting
                            ? null
                            : (_) => setState(() => _reason = reason),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _detailsController,
                  enabled: !_submitting,
                  maxLines: 3,
                  maxLength: 2000,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  decoration: InputDecoration(
                    labelText: 'Additional details (optional)',
                    hintText:
                        'What went wrong? Leave out names and contact details.',
                    alignLabelWithHint: true,
                    errorText: _error,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.coral,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _submitting ? null : _submit,
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.flag_rounded),
                  label: Text(_submitting ? 'Sending…' : 'Send Report'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
