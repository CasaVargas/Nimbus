import Foundation

/// The words shown for an rclone option on a setup or edit page.
///
/// rclone names options in snake_case (`access_key_id`, `key_file_pass`).
/// The ones people meet most have written labels; everything else is made
/// readable mechanically, so no page ever shows a raw option name.
enum ConfigFieldLabel {
    static func label(forOption name: String) -> String {
        if let written = writtenLabel(forOption: name) { return written }
        return humanized(name)
    }

    /// What a pop-up menu shows for one of an option's suggested values:
    /// rclone's description of it when there is one, otherwise the value.
    static func choiceLabel(value: String, help: String) -> String {
        let firstLine = help
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        if let firstLine { return firstLine }
        return value.isEmpty
            ? String(localized: "Default choice", defaultValue: "Default",
                     comment: "The choice in a pop-up menu that leaves an rclone option at its default. Shown when rclone gives no description for it.")
            : value
    }

    /// The written label of an option, or nil when it has none. One `case`
    /// per option, each with a literal key so it reaches the String Catalog.
    /// The cases are rclone option names and never change; only the label
    /// text is translated. Notes say what the option is for, and which ones
    /// are secrets (a key, a password, a token), so a translator doesn't
    /// pick a word that reads as a different kind of "key".
    private static func writtenLabel(forOption name: String) -> String? {
        switch name {
        // Sign-in plumbing (OAuth services, "Show all options")
        case "client_id": return String(localized: "OAuth client ID option", defaultValue: "Client ID",
                comment: "Label of the rclone option `client_id` on a setup or edit page: the OAuth client ID of the person's own app registration with the service (Google, Microsoft, Dropbox and others). Optional; left blank, Nimbus uses its own.")
        case "client_secret": return String(localized: "OAuth client secret option", defaultValue: "Client secret",
                comment: "Label of the rclone option `client_secret` on a setup or edit page. It holds a secret: the OAuth client secret of the person's own app registration with the service. Optional.")
        case "scope": return String(localized: "Access level",
                comment: "Label of the rclone option `scope` on a setup or edit page: the permissions (OAuth scope) Nimbus asks the service for when signing in, such as read-only or full access.")
        case "root_folder_id": return String(localized: "Root folder ID",
                comment: "Label of the rclone option `root_folder_id` on a setup or edit page.")
        case "service_account_file": return String(localized: "Service account file",
                comment: "Label of the rclone option `service_account_file` on a setup or edit page.")
        case "team_drive": return String(localized: "Shared drive ID",
                comment: "Label of the rclone option `team_drive` on a setup or edit page.")
        case "auth_url": return String(localized: "Sign-in URL",
                comment: "Label of the rclone option `auth_url` on a setup or edit page.")
        case "token_url": return String(localized: "Token URL",
                comment: "Label of the rclone option `token_url` on a setup or edit page.")
        // S3 and compatible
        case "provider": return String(localized: "Provider option", defaultValue: "Provider",
                comment: "Label of the rclone option `provider` on a setup or edit page.")
        case "env_auth": return String(localized: "Use credentials from this Mac",
                comment: "Label of the rclone option `env_auth` on a setup or edit page.")
        case "access_key_id": return String(localized: "Access key ID",
                comment: "Label of the rclone option `access_key_id` on a setup or edit page. It is the public half of an S3-style key pair (the ID, not the secret).")
        case "secret_access_key": return String(localized: "Secret access key",
                comment: "Label of the rclone option `secret_access_key` on a setup or edit page. It holds a secret: the second half of an S3-style key pair, which is a password.")
        case "region": return String(localized: "Region option", defaultValue: "Region",
                comment: "Label of the rclone option `region` on a setup or edit page.")
        case "endpoint": return String(localized: "Endpoint option", defaultValue: "Endpoint",
                comment: "Label of the rclone option `endpoint` on a setup or edit page: the web address (URL or host name) of the service's API, for example an S3-compatible server. Many services leave it blank.")
        case "location_constraint": return String(localized: "Location constraint",
                comment: "Label of the rclone option `location_constraint` on a setup or edit page: the region (location) in which an S3-style service creates new buckets.")
        case "acl": return String(localized: "Access control",
                comment: "Label of the rclone option `acl` on a setup or edit page: the access control list (ACL) applied to objects Nimbus uploads to an S3-style service, such as private or public-read.")
        case "server_side_encryption": return String(localized: "Server-side encryption",
                comment: "Label of the rclone option `server_side_encryption` on a setup or edit page.")
        case "storage_class": return String(localized: "Storage class",
                comment: "Label of the rclone option `storage_class` on a setup or edit page.")
        case "bucket_acl": return String(localized: "Bucket access control",
                comment: "Label of the rclone option `bucket_acl` on a setup or edit page: the access control list (ACL) applied to a bucket when Nimbus creates it on an S3-style service.")
        // SFTP, FTP, WebDAV and other servers
        case "host": return String(localized: "Server address",
                comment: "Label of the rclone option `host` on a setup or edit page.")
        case "user": return String(localized: "User name",
                comment: "Label of the rclone option `user` on a setup or edit page.")
        case "port": return String(localized: "Port option", defaultValue: "Port",
                comment: "Label of the rclone option `port` on a setup or edit page.")
        case "pass": return String(localized: "Password option", defaultValue: "Password",
                comment: "Label of an rclone option that holds a password, used by many backends (the options named `pass` and `password`, for example an account on a server or a cloud login). It holds a secret.")
        case "key_file": return String(localized: "Private key file",
                comment: "Label of the rclone option `key_file` on a setup or edit page.")
        case "key_file_pass": return String(localized: "Private key passphrase",
                comment: "Label of the rclone option `key_file_pass` on a setup or edit page. It holds a secret: the passphrase that unlocks a private key file.")
        case "key_pem": return String(localized: "Private key",
                comment: "Label of the rclone option `key_pem` on a setup or edit page. It holds a secret: the private key itself, pasted as text.")
        case "key_use_agent": return String(localized: "Use the SSH agent",
                comment: "Label of the rclone option `key_use_agent` on a setup or edit page.")
        case "known_hosts_file": return String(localized: "Known hosts file",
                comment: "Label of the rclone option `known_hosts_file` on a setup or edit page.")
        case "url": return String(localized: "Server URL",
                comment: "Label of the rclone option `url` on a setup or edit page.")
        case "vendor": return String(localized: "Server type",
                comment: "Label of the rclone option `vendor` on a setup or edit page: which server software a WebDAV server runs (Nextcloud, ownCloud, SharePoint and so on), so Nimbus can use its extensions.")
        case "bearer_token": return String(localized: "Bearer token",
                comment: "Label of the rclone option `bearer_token` on a setup or edit page. It holds a secret: an access token sent as a bearer token.")
        case "tls": return String(localized: "Use TLS",
                comment: "Label of the rclone option `tls` on a setup or edit page.")
        case "explicit_tls": return String(localized: "Use explicit TLS",
                comment: "Label of the rclone option `explicit_tls` on a setup or edit page.")
        // Backblaze B2 and similar key pairs
        case "account": return String(localized: "Account ID",
                comment: "Label of the rclone option `account` on a setup or edit page. Several backends have an option with this name; the written label fits Backblaze B2, where it is the account ID or application key ID (not secret).")
        case "key": return String(localized: "Application key",
                comment: "Label of the rclone option `key` on a setup or edit page. Several backends have an option with this name; the written label fits Backblaze B2, where it is the application key. It holds a secret.")
        case "hard_delete": return String(localized: "Delete files permanently",
                comment: "Label of the rclone option `hard_delete` on a setup or edit page.")
        // Encryption wrapper
        case "remote": return String(localized: "Cloud and folder",
                comment: "Label of the rclone option `remote` on a setup or edit page: for an encrypted folder, the cloud and folder whose files it encrypts (rclone calls this the underlying remote).")
        case "filename_encryption": return String(localized: "File name encryption",
                comment: "Label of the rclone option `filename_encryption` on a setup or edit page.")
        case "directory_name_encryption": return String(localized: "Encrypt folder names",
                comment: "Label of the rclone option `directory_name_encryption` on a setup or edit page.")
        case "password": return String(localized: "Password option", defaultValue: "Password",
                comment: "Label of an rclone option that holds a password, used by many backends (the options named `pass` and `password`, for example an account on a server or a cloud login). It holds a secret.")
        case "password2": return String(localized: "Salt password",
                comment: "Label of the rclone option `password2` on a setup or edit page. It holds a secret: a second password (a salt) that strengthens an encrypted folder's password.")
        default: return nil
        }
    }

    /// Kept upper-case wherever they appear as a word.
    private static let acronyms: Set<String> = [
        "id", "url", "ssh", "api", "acl", "kms", "sse", "tls", "ssl", "http", "https", "ftp", "sftp",
        "s3", "b2", "iam", "sts", "arn", "nfs", "smb", "dns", "ip", "uid", "gid", "utf8", "oauth", "jwt", "pem",
    ]

    private static func humanized(_ name: String) -> String {
        let words = name.split(separator: "_").map(String.init)
        guard !words.isEmpty else {
            return String(localized: "Unnamed setting", defaultValue: "Setting",
                          comment: "Label of a setup option that has no name at all. A last resort, almost never shown.")
        }
        return words.enumerated().map { index, word in
            let lower = word.lowercased()
            if acronyms.contains(lower) { return lower.uppercased() }
            // "http2", "md5sum": keep a leading acronym's letters upper-case.
            if let split = lower.firstIndex(where: \.isNumber) {
                let head = String(lower[..<split])
                if acronyms.contains(head) || head == "md" || head == "sha" {
                    return head.uppercased() + lower[split...]
                }
            }
            return index == 0 ? lower.prefix(1).uppercased() + lower.dropFirst() : lower
        }
        .joined(separator: " ")
    }
}
