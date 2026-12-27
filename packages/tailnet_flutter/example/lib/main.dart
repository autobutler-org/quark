import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:tailnet_flutter/services/tunnel_token_client.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

void main() => runApp(const MaterialApp(home: TailnetPage()));

/// Joins a tailnet with an auth key, shows the node's status, and sends a GET
/// to a machine on the tailnet through the node's proxy.
class TailnetPage extends StatefulWidget {
  /// Creates the page.
  const TailnetPage({super.key});

  @override
  State<TailnetPage> createState() => _TailnetPageState();
}

class _TailnetPageState extends State<TailnetPage> {
  final _tunnel = EmbeddedTunnel();
  late final _client = TunnelTokenHttpClient(
    HttpClient(),
    credentials: () => _tunnel.proxyCredentials,
    onUnavailable: () => _say('The upstream did not answer over the tailnet.'),
  );
  late final StreamSubscription<TunnelStatus> _statusSubscription;

  final _controlUrl = TextEditingController(
    text: 'https://controlplane.tailscale.com',
  );
  final _authKey = TextEditingController();
  final _upstream = TextEditingController(text: 'http://100.64.0.1');

  var _status = const TunnelStatus(state: TunnelState.stopped);
  var _isBusy = false;
  var _message = '';

  @override
  void initState() {
    super.initState();
    _statusSubscription = _tunnel.watchStatus().listen(
      (status) => setState(() => _status = status),
    );
    _tunnel.watchLifecycle((_) {});
  }

  @override
  void dispose() {
    unawaited(_statusSubscription.cancel());
    _client.close();
    _controlUrl.dispose();
    _authKey.dispose();
    _upstream.dispose();
    super.dispose();
  }

  void _say(String message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _run(Future<String> Function() action) async {
    setState(() => _isBusy = true);
    try {
      _say(await action());
    } on TunnelException catch (error) {
      _say('${error.code.name}: ${error.message}');
    } on IOException catch (error) {
      _say('$error');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<String> _join() async {
    await _tunnel.enroll(
      controlUrl: _controlUrl.text.trim(),
      authKey: _authKey.text.trim(),
      upstream: _upstream.text.trim(),
      certSha256: '',
    );
    _authKey.clear();
    return 'Joined.';
  }

  /// Starts the node again from its saved enrollment if it is not running.
  Future<String> _fetch() async {
    final proxy = await _tunnel.proxyUrl(_upstream.text.trim(), certSha256: '');
    if (proxy == null) return 'Not joined yet.';
    final response = await (await _client.getUrl(Uri.parse(proxy))).close();
    final start = await response
        .transform(const Utf8Decoder(allowMalformed: true))
        .firstWhere((_) => true, orElse: () => '');
    return 'HTTP ${response.statusCode}\n'
        '${start.length > 500 ? start.substring(0, 500) : start}';
  }

  Future<String> _forget() async {
    await _tunnel.forget();
    return 'Deleted this device\'s keys.';
  }

  @override
  Widget build(BuildContext context) {
    final canAct = EmbeddedTunnel.runsOnDeviceNode && !_isBusy;
    return Scaffold(
      appBar: AppBar(title: const Text('tailnet_flutter')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!EmbeddedTunnel.runsOnDeviceNode)
              const Text('This platform cannot run a node.'),
            Text('State: ${_status.state.name}'),
            Text('Addresses: ${_status.tailnetIPs.join(', ')}'),
            TextField(
              controller: _controlUrl,
              decoration: const InputDecoration(labelText: 'Control URL'),
            ),
            TextField(
              controller: _authKey,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Auth key'),
            ),
            TextField(
              controller: _upstream,
              decoration: const InputDecoration(labelText: 'Upstream'),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: canAct ? () => _run(_join) : null,
                  child: const Text('Join'),
                ),
                OutlinedButton(
                  onPressed: canAct ? () => _run(_fetch) : null,
                  child: const Text('GET through the proxy'),
                ),
                TextButton(
                  onPressed: canAct ? () => _run(_forget) : null,
                  child: const Text('Forget'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(_message),
          ],
        ),
      ),
    );
  }
}
