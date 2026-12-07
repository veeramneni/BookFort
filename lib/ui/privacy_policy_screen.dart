import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

void openPrivacyPolicy(BuildContext context) {
  Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => const PrivacyPolicyScreen()));
}

class PrivacyPolicyScreen extends StatefulWidget {
  const PrivacyPolicyScreen({super.key});

  @override
  State<PrivacyPolicyScreen> createState() => _PrivacyPolicyScreenState();
}

class _PrivacyPolicyScreenState extends State<PrivacyPolicyScreen> {
  // Use the website source bundled at build time. Only text is rendered:
  // no scripts, browser navigation, phone calls or email intents.
  final _policy = rootBundle
      .loadString('landing/privacy.html', cache: false)
      .then((source) {
        final main = html.parse(source).querySelector('main')!;
        return main.querySelectorAll('h2, p, li, address');
      });

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy Policy')),
      body: SafeArea(
        child: FutureBuilder(
          future: _policy,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Center(
                child: Text('Could not load the privacy policy.'),
              );
            }
            final blocks = snapshot.data;
            if (blocks == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final block in blocks)
                        if (block.localName == 'h2')
                          Padding(
                            padding: const EdgeInsets.only(top: 16, bottom: 10),
                            child: Semantics(
                              header: true,
                              child: Text(block.text, style: t.titleLarge),
                            ),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text.rich(
                              _paragraph(block),
                              style: block.classes.contains('legal-date')
                                  ? t.bodySmall
                                  : t.bodyLarge,
                            ),
                          ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

TextSpan _paragraph(dom.Element block) {
  return TextSpan(
    children: [
      for (final node in block.nodes)
        if (node is dom.Element && node.localName == 'br')
          const TextSpan(text: '\n')
        else
          TextSpan(
            text: block.localName == 'address'
                ? node.text?.trim()
                : node.text?.replaceAll(RegExp(r'\s+'), ' '),
            style: node is dom.Element && node.localName == 'strong'
                ? const TextStyle(fontWeight: FontWeight.bold)
                : null,
          ),
    ],
  );
}
