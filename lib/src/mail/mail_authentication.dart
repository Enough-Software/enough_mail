import 'dart:convert';

import 'package:json_annotation/json_annotation.dart';

import '../discover/client_config.dart';
import '../exception.dart';
import '../imap/imap_client.dart';
import '../pop/pop_client.dart';
import '../private/util/non_nullable.dart';
import '../smtp/smtp_client.dart';

part 'mail_authentication.g.dart';

/// Contains an authentication for a mail service
/// See [PlainAuthentication], [OauthAuthentication] and [NtlmAuthentication].
abstract class MailAuthentication {
  /// Creates a new authentication with the given [typeName]
  const MailAuthentication(this.authentication);

  /// Creates a new [MailAuthentication] from the given [json]
  factory MailAuthentication.fromJson(Map<String, dynamic> json) {
    final authentication = json['authentication'] ?? json['typeName'];
    switch (authentication) {
      case 'plain':
        return PlainAuthentication.fromJson(json);
      case 'ntlm':
        return NtlmAuthentication.fromJson(json);
      case 'oauth':
      case 'oauth2':
        return OauthAuthentication.fromJson(json);
    }
    throw InvalidArgumentException(
      'unsupported MailAuthentication type [$authentication]',
    );
  }

  /// Converts this [MailAuthentication] to JSON
  ///
  /// Note that the JSON contains the credentials in clear text, so it must
  /// only be persisted in a protected location.
  Map<String, dynamic> toJson();

  static const _secretKeys = {'password', 'access_token', 'refresh_token'};

  /// Returns a deep copy of [json] in which every secret value, i.e. every
  /// `password`, `access_token` and `refresh_token`, is replaced by `***`.
  ///
  /// Used by the `toString()` implementations so that interpolating an
  /// account, server configuration or token into log output does not leak
  /// credentials.
  static Map<String, dynamic> redactSecrets(Map<String, dynamic> json) {
    Object? redact(Object? value) {
      if (value is Map) {
        return <String, dynamic>{
          for (final entry in value.entries)
            entry.key.toString(): _secretKeys.contains(entry.key)
                ? '***'
                : redact(entry.value),
        };
      }
      if (value is List) {
        return value.map(redact).toList();
      }

      return value;
    }

    return redact(json)! as Map<String, dynamic>;
  }

  /// The type of this authentication
  final Authentication authentication;

  /// The name of this authentication type, e.g. `plain` or `oauth2`
  String get typeName => authentication.name;

  /// Authenticates with the specified mail service
  Future<void> authenticate(
    ServerConfig serverConfig, {
    ImapClient? imap,
    PopClient? pop,
    SmtpClient? smtp,
  });
}

/// Base class for authentications with user-names
abstract class UserNameBasedAuthentication extends MailAuthentication {
  /// Creates a new user name based auth
  const UserNameBasedAuthentication(this.userName, super.authentication);

  /// The user name
  final String userName;

  /// Copies this authentication with the new [userName]
  UserNameBasedAuthentication copyWithUserName(String userName);
}

/// Provides a simple username-password authentication
@JsonSerializable()
class PlainAuthentication extends UserNameBasedAuthentication {
  /// Creates a new plain authentication
  /// with the given [userName] and [password].
  const PlainAuthentication(String userName, this.password)
    : super(userName, Authentication.plain);

  /// Creates a new [PlainAuthentication] from the given [json]
  factory PlainAuthentication.fromJson(Map<String, dynamic> json) =>
      _$PlainAuthenticationFromJson(json);

  /// Converts this [PlainAuthentication] to JSON
  @override
  Map<String, dynamic> toJson() =>
      _$PlainAuthenticationToJson(this)..['typeName'] = typeName;

  /// The password
  final String password;

  @override
  Future<void> authenticate(
    ServerConfig serverConfig, {
    ImapClient? imap,
    PopClient? pop,
    SmtpClient? smtp,
  }) async {
    final name = userName;
    final pwd = password;
    switch (serverConfig.type) {
      case ServerType.imap:
        await imap.toValueOrThrow('no [ImapClient] found').login(name, pwd);
        break;
      case ServerType.pop:
        await pop.toValueOrThrow('no [PopClient] found').login(name, pwd);
        break;
      case ServerType.smtp:
        if (smtp == null) {
          throw ArgumentError('no [SmtpClient] found');
        }
        final authMechanism = smtp.serverInfo.supportsAuth(AuthMechanism.plain)
            ? AuthMechanism.plain
            : smtp.serverInfo.supportsAuth(AuthMechanism.login)
            ? AuthMechanism.login
            : AuthMechanism.cramMd5;
        await smtp.authenticate(name, pwd, authMechanism);
        break;
      default:
        throw InvalidArgumentException(
          'Unknown server type ${serverConfig.typeName}',
        );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PlainAuthentication &&
      other.userName == userName &&
      other.password == password;

  @override
  int get hashCode => Object.hash(userName, password);

  @override
  UserNameBasedAuthentication copyWithUserName(String userName) =>
      PlainAuthentication(userName, password);

  /// Copies this authentication with the given values
  PlainAuthentication copyWith({String? userName, String? password}) =>
      PlainAuthentication(userName ?? this.userName, password ?? this.password);
}

/// Explicit NTLMv2 authentication for legacy servers over TLS.
class NtlmAuthentication extends UserNameBasedAuthentication {
  /// Creates NTLM credentials. Use [domain] or a `DOMAIN\\user` login name.
  const NtlmAuthentication(String userName, this.password, {this.domain})
    : super(userName, Authentication.ntlm);

  /// Restores credentials from JSON. Only persist this JSON securely.
  factory NtlmAuthentication.fromJson(Map<String, dynamic> json) =>
      NtlmAuthentication(
        json['userName'] as String,
        json['password'] as String,
        domain: json['domain'] as String?,
      );

  /// The account password.
  final String password;

  /// The optional Windows domain, independent of the mail server hostname.
  final String? domain;

  @override
  Map<String, dynamic> toJson() => {
    'authentication': typeName,
    'typeName': typeName,
    'userName': userName,
    'password': password,
    if (domain != null) 'domain': domain,
  };

  @override
  Future<void> authenticate(
    ServerConfig serverConfig, {
    ImapClient? imap,
    PopClient? pop,
    SmtpClient? smtp,
  }) async {
    switch (serverConfig.type) {
      case ServerType.imap:
        await imap
            .toValueOrThrow('no [ImapClient] found')
            .authenticateWithNtlm(userName, password, domain: domain);
      case ServerType.pop:
        await pop
            .toValueOrThrow('no [PopClient] found')
            .authenticateWithNtlm(userName, password, domain: domain);
      case ServerType.smtp:
        await smtp
            .toValueOrThrow('no [SmtpClient] found')
            .authenticateWithNtlm(userName, password, domain: domain);
      default:
        throw InvalidArgumentException(
          'Unknown server type ${serverConfig.typeName}',
        );
    }
  }

  @override
  NtlmAuthentication copyWithUserName(String userName) =>
      NtlmAuthentication(userName, password, domain: domain);

  @override
  bool operator ==(Object other) =>
      other is NtlmAuthentication &&
      other.userName == userName &&
      other.password == password &&
      other.domain == domain;

  @override
  int get hashCode => Object.hash(userName, password, domain);
}

/// Contains an OAuth compliant token
@JsonSerializable()
class OauthToken {
  /// Creates a new token
  const OauthToken({
    required this.accessToken,
    required this.expiresIn,
    required this.refreshToken,
    required this.scope,
    required this.tokenType,
    required this.created,
    this.provider,
  });

  /// Creates a new [OauthToken] from the given [json]
  factory OauthToken.fromJson(Map<String, dynamic> json) =>
      _$OauthTokenFromJson(json);

  /// Parses a new token from the given [text].
  factory OauthToken.fromText(
    String text, {
    String? provider,
    String? refreshToken,
  }) {
    final json = jsonDecode(text);
    if (provider != null) {
      json['provider'] = provider;
    }
    if (refreshToken != null && json['refresh_token'] == null) {
      json['refresh_token'] = refreshToken;
    }
    if (json['created'] == null) {
      json['created'] = DateTime.now().toUtc().toIso8601String();
    }

    return OauthToken.fromJson(json);
  }

  /// Converts this [OauthToken] to JSON.
  Map<String, dynamic> toJson() => _$OauthTokenToJson(this);

  /// Token for API access
  @JsonKey(name: 'access_token')
  final String accessToken;

  /// Expiration in seconds from [created] time
  ///
  /// Compare [expiresDateTime], [willExpireIn]
  /// and [isExpired]
  @JsonKey(name: 'expires_in')
  final int expiresIn;

  /// Token for refreshing the [accessToken]
  @JsonKey(name: 'refresh_token')
  final String refreshToken;

  /// Granted scope(s) for access
  final String scope;

  /// Type of the token
  @JsonKey(name: 'token_type')
  final String tokenType;

  /// UTC time of creation of this token
  ///
  /// Typically `DateTime.now().toUtc()`
  final DateTime created;

  /// Optional, implementation-specific provider
  final String? provider;

  /// Checks if this token is expired
  ///
  /// Compare [willExpireIn] and [isValid]
  bool get isExpired => expiresDateTime.isBefore(DateTime.now().toUtc());

  /// Checks if the token is already expired or will expire
  /// within the given (positive) [duration], e.g.
  /// `const Duration(minutes: 15)`.
  bool willExpireIn(Duration duration) =>
      expiresDateTime.isBefore(DateTime.now().toUtc().add(duration));

  /// Retrieves the expiry date time
  ///
  /// Compare [willExpireIn]
  DateTime get expiresDateTime => created.add(Duration(seconds: expiresIn));

  /// Checks if this token is still valid, ie not expired.
  ///
  /// Compare [isExpired]
  bool get isValid => !isExpired;

  /// Refreshes this token with the new [accessToken] and [expiresIn].
  ///
  /// Specify the [refreshToken] when the provider rotated it, otherwise the
  /// current one is kept.
  OauthToken copyWith(
    String accessToken,
    int expiresIn, {
    String? refreshToken,
    String? scope,
  }) => OauthToken(
    accessToken: accessToken,
    expiresIn: expiresIn,
    refreshToken: refreshToken ?? this.refreshToken,
    scope: scope ?? this.scope,
    tokenType: tokenType,
    provider: provider,
    created: DateTime.now().toUtc(),
  );

  @override
  bool operator ==(Object other) =>
      other is OauthToken &&
      other.accessToken == accessToken &&
      other.refreshToken == refreshToken &&
      other.expiresIn == expiresIn &&
      other.scope == scope &&
      other.tokenType == tokenType &&
      other.created == created &&
      other.provider == provider;

  @override
  int get hashCode => Object.hash(
    accessToken,
    refreshToken,
    expiresIn,
    scope,
    tokenType,
    created,
    provider,
  );

  /// A JSON representation of this token with the secrets redacted.
  ///
  /// Use [toJson] to persist the token.
  @override
  String toString() => jsonEncode(MailAuthentication.redactSecrets(toJson()));
}

/// Provides an OAuth-compliant authentication
@JsonSerializable()
class OauthAuthentication extends UserNameBasedAuthentication {
  /// Creates a new authentication
  const OauthAuthentication(String userName, this.token)
    : super(userName, Authentication.oauth2);

  /// Creates a new [OauthAuthentication] from the given [json]
  factory OauthAuthentication.fromJson(Map<String, dynamic> json) =>
      _$OauthAuthenticationFromJson(json);

  /// Creates an OauthAuthentication from the given [userName]
  /// and [oauthTokenText] in JSON.
  ///
  /// Optionally specify the [provider] for identifying tokens later.
  factory OauthAuthentication.from(
    String userName,
    String oauthTokenText, {
    String? provider,
  }) {
    final token = OauthToken.fromText(oauthTokenText, provider: provider);

    return OauthAuthentication(userName, token);
  }

  /// Converts this [OauthAuthentication] to JSON.
  @override
  Map<String, dynamic> toJson() =>
      _$OauthAuthenticationToJson(this)..['typeName'] = typeName;

  /// Token for the access
  final OauthToken token;

  @override
  Future<void> authenticate(
    ServerConfig serverConfig, {
    ImapClient? imap,
    PopClient? pop,
    SmtpClient? smtp,
  }) async {
    final userName = this.userName;
    final accessToken = token.accessToken;
    switch (serverConfig.type) {
      case ServerType.imap:
        await imap
            .toValueOrThrow('no [ImapClient] found')
            .authenticateWithOAuth2(userName, accessToken);
        break;
      case ServerType.pop:
        await pop
            .toValueOrThrow('no [PopClient] found')
            .authenticateWithOAuth2(userName, accessToken);
        break;
      case ServerType.smtp:
        await smtp
            .toValueOrThrow('no [SmtpClient] found')
            .authenticate(userName, accessToken, AuthMechanism.xoauth2);
        break;
      default:
        throw InvalidArgumentException(
          'Unknown server type ${serverConfig.typeName}',
        );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is OauthAuthentication &&
      other.userName == userName &&
      other.token.accessToken == token.accessToken;

  @override
  int get hashCode => Object.hash(userName, token.accessToken);

  /// Copies this [OauthAuthentication] with the given [token]
  OauthAuthentication copyWith({String? userName, OauthToken? token}) =>
      OauthAuthentication(userName ?? this.userName, token ?? this.token);

  @override
  UserNameBasedAuthentication copyWithUserName(String userName) =>
      OauthAuthentication(userName, token);
}
