import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../mail_address.dart';
import '../mime_data.dart';
import '../mime_message.dart';
import '../private/smtp/commands/all_commands.dart';
import '../private/smtp/commands/smtp_auth_ntlm_command.dart';
import '../private/smtp/smtp_command.dart';
import '../private/util/client_base.dart';
import '../private/util/ntlm.dart';
import '../private/util/uint8_list_reader.dart';
import 'smtp_events.dart';
import 'smtp_exception.dart';
import 'smtp_response.dart';

/// Keeps information about the remote SMTP server
///
/// Persist this information to improve initialization times.
class SmtpServerInfo {
  /// Creates a new server information
  SmtpServerInfo(this.host, this.port, {required this.isSecure});

  /// The remote host
  final String host;

  /// Is a secure connection being used (from the start)?
  final bool isSecure;

  /// The remote port
  final int port;

  /// The maximum message size in bytes
  int? maxMessageSize;

  /// The server capabilities
  List<String> capabilities = <String>[];

  /// The supported authentication mechanisms
  List<AuthMechanism> authMechanisms = <AuthMechanism>[];

  /// Checks of the specified [authMechanism] is supported.
  bool supportsAuth(AuthMechanism authMechanism) =>
      authMechanisms.contains(authMechanism);

  /// Checks if the server supports sending of `8bit` encoded messages.
  bool get supports8BitMime => capabilities.contains('8BITMIME');

  /// Checks if the server supports chunked message transfer
  /// using the `BDATA` command.
  ///
  /// Compare https://tools.ietf.org/html/rfc3030 for details
  bool get supportsChunking => capabilities.contains('CHUNKING');

  /// Checks if the server supports (and usually expects)
  /// switching to SSL connection before authentication.
  bool get supportsStartTls => capabilities.contains('STARTTLS');

  /// Checks if the given capability is supported, e.g.
  /// `final supportsPipelining = smtpClient.serverInfo.supports(PIPELINING);`.
  bool supports(String capability) => capabilities.contains(capability);
}

/// Defines the available authentication mechanism
enum AuthMechanism {
  /// PLAIN text authentication
  ///
  /// Should only be used over SSL protected connections.
  /// Compare https://tools.ietf.org/html/rfc4616.
  plain,

  /// LOGIN authentication
  ///
  /// Should only be used over SSL protected connections. Compare https://datatracker.ietf.org/doc/draft-murchison-sasl-login/.
  login,

  /// CRAM-MD5 authentication.
  ///
  /// Compare https://tools.ietf.org/html/rfc2195
  cramMd5,

  /// OAUTH 2.0 authentication
  ///
  /// Compare https://tools.ietf.org/html/rfc6750.
  xoauth2,

  /// NTLMv2 authentication over TLS.
  ntlm,
}

/// Low-level SMTP library for Dart
///
/// Compliant to [Extended SMTP standard](https://tools.ietf.org/html/rfc5321).
class SmtpClient extends ClientBase {
  /// Creates a new instance with the specified [clientDomain]
  /// that is associated with your service's domain,
  /// e.g. `domain.com` or `enough.de`.
  ///
  /// Set [isLogEnabled] to `true` to see log output.
  /// Set the [logName] for adding the name to each log entry.
  /// [onBadCertificate] is an optional handler for unverifiable certificates.
  /// The handler receives the [X509Certificate], and can inspect it and
  /// decide (or let the user decide) whether to accept the connection or not.
  /// The handler should return true to continue the [SecureSocket] connection.
  ///
  /// [securityContext] is an optional [SecurityContext] for mTLS
  /// (mutual TLS / client certificate authentication).
  SmtpClient(
    String clientDomain, {
    bool isLogEnabled = false,
    String? logName,
    bool Function(X509Certificate)? onBadCertificate,
    SecurityContext? securityContext,
  }) : _clientDomain = clientDomain,
       super(
         isLogEnabled: isLogEnabled,
         logName: logName,
         onBadCertificate: onBadCertificate,
         securityContext: securityContext,
       );

  /// Information about the SMTP service
  late SmtpServerInfo serverInfo;

  /// Allows listening to events fired by this [SmtpClient].
  ///
  /// Usage:
  /// ```dart
  /// smtpClient.eventStream
  ///   .whereType<SmtpConnectionLostEvent>()
  ///   .listen((event) {
  ///   _log(event.type);
  /// });
  /// ```
  Stream<SmtpEvent> get eventStream => _eventController.stream;
  final StreamController<SmtpEvent> _eventController =
      StreamController<SmtpEvent>.broadcast();

  final String _clientDomain;

  final Uint8ListReader _uint8listReader = Uint8ListReader();
  final List<String> _pendingReplyLines = [];
  SmtpCommand? _currentCommand;

  @override
  FutureOr<void> onConnectionEstablished(
    ConnectionInfo connectionInfo,
    String serverGreeting,
  ) {
    // discard any partial reply of a previous connection
    _uint8listReader.clear();
    _pendingReplyLines.clear();
    serverInfo = SmtpServerInfo(
      connectionInfo.host,
      connectionInfo.port,
      isSecure: connectionInfo.isSecure,
    );
    log('SMTP: got server greeting $serverGreeting', initial: 'A');
  }

  @override
  void onConnectionError(dynamic error) {
    // a command awaiting its response would otherwise hang forever:
    _failCurrentCommand('connection lost: $error');
    if (!_eventController.isClosed) {
      _eventController.add(SmtpConnectionLostEvent(this));
    }
  }

  @override
  Future<void> disconnect() {
    _failCurrentCommand('client disconnected');

    return super.disconnect();
  }

  /// Fails the current command, if any, with a client error [message]
  void _failCurrentCommand(String message, [StackTrace? stackTrace]) {
    final command = _currentCommand;
    _currentCommand = null;
    if (command != null && !command.completer.isCompleted) {
      command.completer.completeError(
        createClientError(message),
        stackTrace ?? StackTrace.current,
      );
    }
  }

  /// Writes to the socket and fails the [command] when writing fails
  void _write(Future<void> Function() write, SmtpCommand command) =>
      writeOrFail(
        write,
        command.completer,
        onWriteError: () {
          if (_currentCommand == command) {
            _currentCommand = null;
            if (command is SmtpAuthNtlmCommand) {
              unawaited(disconnect());
            }
          }
        },
      );

  @override
  void onDataReceived(Uint8List data) {
    _uint8listReader.add(data);
    final lines = _uint8listReader.readLines();
    if (lines == null) {
      return;
    }
    // RFC 5321 section 4.2: a multi-line reply consists of `NNN-text` lines
    // and ends with a `NNN text` (or bare `NNN`) line. The lines of a reply
    // may arrive in separate chunks, so collect them until the final line.
    for (final line in lines) {
      if (line.isEmpty) {
        continue;
      }
      _pendingReplyLines.add(line);
      if (_isFinalReplyLine(line)) {
        final reply = List<String>.of(_pendingReplyLines);
        _pendingReplyLines.clear();
        onServerResponse(reply);
      }
    }
  }

  /// Checks if [line] ends a (possibly multi-line) reply.
  ///
  /// Malformed lines without a reply code end the reply as well, so that
  /// the pending command fails instead of waiting forever.
  static bool _isFinalReplyLine(String line) {
    if (line.length < 3) {
      return true;
    }
    for (var i = 0; i < 3; i++) {
      final code = line.codeUnitAt(i);
      if (code < 48 || code > 57) {
        return true;
      }
    }

    return line.length == 3 || line.codeUnitAt(3) != 45; // '-'
  }

  /// Issues the enhanced helo command to find out the service capabilities
  ///
  /// EHLO or HELO always needs to be the first command
  /// that is sent to the SMTP server.
  Future<SmtpResponse> ehlo() async {
    final result = await sendCommand(SmtpEhloCommand(_clientDomain));
    // A fresh EHLO replaces everything announced before, in particular the
    // capabilities received in clear text before STARTTLS (RFC 3207 4.2).
    serverInfo
      ..capabilities = <String>[]
      ..authMechanisms = <AuthMechanism>[]
      ..maxMessageSize = null;
    for (final line in result.responseLines) {
      if (line.code == 250) {
        serverInfo.capabilities.add(line.message);
        final tokens = line.message.toUpperCase().split(RegExp(r'[ \t]+'));
        if (tokens.first == 'AUTH') {
          for (final token in tokens.skip(1)) {
            final mechanism = switch (token) {
              'PLAIN' => AuthMechanism.plain,
              'LOGIN' => AuthMechanism.login,
              'CRAM-MD5' => AuthMechanism.cramMd5,
              'XOAUTH2' => AuthMechanism.xoauth2,
              'NTLM' => AuthMechanism.ntlm,
              _ => null,
            };
            if (mechanism != null && !serverInfo.supportsAuth(mechanism)) {
              serverInfo.authMechanisms.add(mechanism);
            }
          }
        } else if (line.message.startsWith('SIZE ')) {
          final maxSizeText = line.message.substring('SIZE '.length);
          serverInfo.maxMessageSize = int.tryParse(maxSizeText);
        }
      }
    }

    return result;
  }

  /// Upgrades the current insure connection to SSL.
  ///
  /// Opportunistic TLS (Transport Layer Security) refers to extensions
  /// in plain text communication protocols, which offer a way to upgrade
  /// a plain text connection
  /// to an encrypted (TLS or SSL) connection instead of using a separate
  ///  port for encrypted communication.
  Future<SmtpResponse> startTls() async {
    final response = await sendCommand(SmtpStartTlsCommand());
    if (!response.isOkStatus) {
      // sendCommand already fails 4xx/5xx replies, this guards the rest
      throw SmtpException(this, response);
    }
    log('STARTTLS: upgrading socket to secure one...', initial: 'A');
    await upgradeToSslSocket();
    await ehlo();

    return response;
  }

  /// Throws an [SmtpException] when the envelope addresses cannot be used in
  /// `MAIL FROM` and `RCPT TO`, so that callers only have to handle SMTP
  /// exceptions and no argument errors from the command constructors.
  void _checkEnvelope(String? fromEmail, List<String> recipientEmails) {
    if (recipientEmails.isEmpty) {
      throw SmtpException(this, SmtpResponse(['500 no recipients']));
    }
    final senderError = envelopeAddressError(fromEmail, 'sender');
    if (senderError != null) {
      throw SmtpException.message(this, senderError);
    }
    for (final recipient in recipientEmails) {
      final recipientError = envelopeAddressError(recipient, 'recipient');
      if (recipientError != null) {
        throw SmtpException.message(this, recipientError);
      }
    }
  }

  /// Sends the specified [message].
  ///
  /// Set [use8BitEncoding] to `true` for sending a UTF-8 encoded message body.
  /// Specify [from] in case the originator is different from the `From`
  /// header in the message.
  /// Optionally specify the [recipients], in which case the recipients
  /// defined in the message are ignored.
  Future<SmtpResponse> sendMessage(
    MimeMessage message, {
    bool use8BitEncoding = false,
    MailAddress? from,
    List<MailAddress>? recipients,
  }) {
    final recipientEmails = recipients != null
        ? recipients.map((r) => r.email).toList()
        : message.recipientAddresses;
    _checkEnvelope(from?.email ?? message.fromEmail, recipientEmails);

    return sendCommand(
      SmtpSendMailCommand(
        message,
        from,
        recipientEmails,
        use8BitEncoding: use8BitEncoding,
      ),
    );
  }

  /// Sends the specified message [data] [from] to the [recipients].
  ///
  /// Set [use8BitEncoding] to `true` for sending a UTF-8 encoded message body.
  Future<SmtpResponse> sendMessageData(
    MimeData data,
    MailAddress from,
    List<MailAddress> recipients, {
    bool use8BitEncoding = false,
  }) {
    final recipientEmails = recipients.map((r) => r.email).toList();
    _checkEnvelope(from.email, recipientEmails);

    return sendCommand(
      SmtpSendMailDataCommand(
        data,
        from,
        recipientEmails,
        use8BitEncoding: use8BitEncoding,
      ),
    );
  }

  /// Sends the specified message [text] [from] to the [recipients].
  ///
  /// In contrast to the other methods the text is not modified apart from
  /// the SMTP transparency procedure (RFC 5321 section 4.5.2), i.e. every
  /// line starting with a period gets an additional leading period.
  /// Set [use8BitEncoding] to `true` for sending a UTF-8 encoded message body.
  Future<SmtpResponse> sendMessageText(
    String text,
    MailAddress from,
    List<MailAddress> recipients, {
    bool use8BitEncoding = false,
  }) {
    final recipientEmails = recipients.map((r) => r.email).toList();
    _checkEnvelope(from.email, recipientEmails);

    return sendCommand(
      SmtpSendMailTextCommand(
        text,
        from,
        recipientEmails,
        use8BitEncoding: use8BitEncoding,
      ),
    );
  }

  /// Sends the specified [message] using the `BDAT` SMTP command.
  ///
  /// `BDATA` is supported when the SMTP server announces the `CHUNKING`
  /// capability in its `EHLO` response.
  /// You can query `SmtpServerInfo.supportsChunking` for this.
  ///
  /// Set [use8BitEncoding] to `true` for sending a UTF-8 encoded message body.
  ///
  /// Specify [from] in case the originator is different from the `From`
  /// header in the message.
  ///
  /// Optionally specify the [recipients], in which case the recipients
  /// defined in the message are ignored.
  Future<SmtpResponse> sendChunkedMessage(
    MimeMessage message, {
    required bool supportUnicode,
    bool use8BitEncoding = false,
    MailAddress? from,
    List<MailAddress>? recipients,
  }) {
    final recipientEmails = recipients != null
        ? recipients.map((r) => r.email).toList()
        : message.recipientAddresses;
    _checkEnvelope(from?.email ?? message.fromEmail, recipientEmails);

    return sendCommand(
      SmtpSendBdatMailCommand(
        message,
        from,
        recipientEmails,
        use8BitEncoding: use8BitEncoding,
        supportUnicode: supportUnicode,
      ),
    );
  }

  /// Sends the specified message [data] [from] to the [recipients]
  /// using the `BDAT` SMTP command.
  ///
  /// `BDATA` is supported when the SMTP server announces the `CHUNKING`
  /// capability in its `EHLO` response.
  /// You can query `SmtpServerInfo.supportsChunking` for this.
  ///
  /// Set [use8BitEncoding] to `true` for sending a UTF-8 encoded message body.
  Future<SmtpResponse> sendChunkedMessageData(
    MimeData data,
    MailAddress from,
    List<MailAddress> recipients, {
    required bool supportUnicode,
    bool use8BitEncoding = false,
  }) {
    final recipientEmails = recipients.map((r) => r.email).toList();
    _checkEnvelope(from.email, recipientEmails);

    return sendCommand(
      SmtpSendBdatMailDataCommand(
        data,
        from,
        recipientEmails,
        supportUnicode: supportUnicode,
        use8BitEncoding: use8BitEncoding,
      ),
    );
  }

  /// Sends the specified message [text] [from] to the [recipients]
  /// using the `BDAT` SMTP command.
  ///
  /// `BDATA` is supported when the SMTP server announces the `CHUNKING`
  /// capability in its `EHLO` response.
  /// You can query `SmtpServerInfo.supportsChunking` for this.
  ///
  /// In contrast to the other methods the text is not modified apart from the
  /// padding of `<CR><LF>.<CR><LF>` sequences.
  ///
  /// Set [use8BitEncoding] to `true` for sending a UTF-8 encoded message body.
  Future<SmtpResponse> sendChunkedMessageText(
    String text,
    MailAddress from,
    List<MailAddress> recipients, {
    required bool supportUnicode,
    bool use8BitEncoding = false,
  }) {
    final recipientEmails = recipients.map((r) => r.email).toList();
    _checkEnvelope(from.email, recipientEmails);

    return sendCommand(
      SmtpSendBdatMailTextCommand(
        text,
        from,
        recipientEmails,
        supportUnicode: supportUnicode,
        use8BitEncoding: use8BitEncoding,
      ),
    );
  }

  /// Signs in the user with the given [name] and [password].
  ///
  /// For `AuthMechanism.xoauth2` the [password] must be the OAuth token.
  /// By default the [authMechanism] `AUTH PLAIN` is being used.
  Future<SmtpResponse> authenticate(
    String name,
    String password, [
    AuthMechanism authMechanism = AuthMechanism.plain,
  ]) {
    late SmtpCommand command;
    switch (authMechanism) {
      case AuthMechanism.plain:
        command = SmtpAuthPlainCommand(name, password);
        break;
      case AuthMechanism.login:
        command = SmtpAuthLoginCommand(name, password);
        break;
      case AuthMechanism.cramMd5:
        command = SmtpAuthCramMd5Command(name, password);
        break;
      case AuthMechanism.xoauth2:
        command = SmtpAuthXOauth2Command(name, password);
        break;
      case AuthMechanism.ntlm:
        return authenticateWithNtlm(name, password);
    }

    return sendCommand(command);
  }

  /// Authenticates with NTLMv2 over TLS. Accepts `DOMAIN\\user` or a separate
  /// [domain]. Run [ehlo] first; [startTls] refreshes it automatically.
  Future<SmtpResponse> authenticateWithNtlm(
    String userName,
    String password, {
    String? domain,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final certificate = tlsPeerCertificate;
    if (certificate == null) {
      throw createClientError('NTLM requires a TLS connection');
    }
    if (!serverInfo.supportsAuth(AuthMechanism.ntlm)) {
      throw createClientError('Server does not advertise AUTH NTLM');
    }
    final command = SmtpAuthNtlmCommand(
      NtlmExchange(
        userName,
        password,
        domain: domain,
        certificate: certificate,
      ),
    );
    final response = await sendCommand(command).timeout(
      timeout,
      onTimeout: () {
        unawaited(disconnect());
        throw createClientError('NTLM authentication timed out');
      },
    );
    isLoggedIn = true;
    return response;
  }

  /// Signs the user out and terminates the connection
  Future<SmtpResponse> quit() async {
    final response = await sendCommand(SmtpQuitCommand(this));
    isLoggedIn = false;
    await disconnect();

    return response;
  }

  /// Sends the command to the server
  Future<SmtpResponse> sendCommand(SmtpCommand command) {
    if (_currentCommand != null &&
        (_currentCommand is SmtpAuthNtlmCommand ||
            command is SmtpAuthNtlmCommand)) {
      return Future.error(createClientError('Another SMTP command is pending'));
    }
    final text = command.command;
    _currentCommand = command;
    _write(() => writeText(text, command), command);

    return command.completer.future;
  }

  /// Handles server responses
  void onServerResponse(List<String> responseTexts) {
    final cmd = _currentCommand;
    final ntlm = cmd is SmtpAuthNtlmCommand;
    if (isLogEnabled) {
      if (ntlm) {
        log('NTLM <redacted>', isClient: false);
      } else {
        for (final responseText in responseTexts) {
          log(responseText, isClient: false);
        }
      }
    }
    if (cmd != null) {
      try {
        // parse inside the guard so that a malformed server reply fails the
        // pending command instead of leaving its completer hanging forever
        if (ntlm && responseTexts.any((line) => !_ntlmReply.hasMatch(line))) {
          throw const FormatException('Malformed SMTP NTLM reply');
        }
        final response = SmtpResponse(responseTexts);
        final next = cmd.next(response);
        final text = next?.text;
        final data = next?.data;
        if (text != null) {
          _write(() => writeText(text, ntlm ? 'NTLM <redacted>' : null), cmd);
        } else if (data != null) {
          _write(() => writeData(data), cmd);
        } else if (cmd.isCommandDone(response)) {
          final result = cmd.failureResponse ?? response;
          if (result.isFailedStatus) {
            cmd.completer.completeError(
              ntlm
                  ? createClientError(
                      'NTLM authentication rejected (${result.code})',
                    )
                  : SmtpException(this, result),
            );
          } else {
            cmd.completer.complete(result);
          }
          //_log("Done with command ${_currentCommand.command}");
          _currentCommand = null;
        }
      } catch (exception, stackTrace) {
        if (ntlm) {
          _failCurrentCommand(
            'Invalid NTLM authentication exchange',
            stackTrace,
          );
          unawaited(disconnect());
          return;
        }
        log('Error proceeding to nextCommand: $exception');
        _currentCommand?.completer.completeError(exception, stackTrace);
        _currentCommand = null;
      }
    }
  }

  static final _ntlmReply = RegExp(r'^\d{3}(?:[ -].*)?$');

  @override
  Exception createClientError(String message) =>
      SmtpException.message(this, message);
}
