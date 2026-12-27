# tailnet_flutter example

Joins a tailnet with an auth key, shows the node's status as it changes, and
sends a GET to a machine on the tailnet through the node's proxy.

You need Go on `PATH`, an auth key from your coordination server, and the
address of a machine on the tailnet that serves HTTP.

```bash
flutter run            # an Android or iOS device, or: flutter run -d linux
```

Fill in the control URL, the auth key and the upstream, tap **Join**, then
**GET through the proxy**. **Forget** stops the node and deletes its keys.
