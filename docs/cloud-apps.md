# Dropbox and OneDrive app registrations

Before anyone can sign in to Dropbox or OneDrive from Parallax, each service needs to know about the app. You register it once, with your own account, and get an ID to put in the code. Both are free.

Parallax signs in the way desktop apps are meant to (OAuth 2 with PKCE), so **neither service gives you a secret to protect**. The IDs are safe to publish in the repository.

Both registrations use the same redirect address:

```
http://localhost:47293/oauth
```

## Dropbox

1. Go to the [Dropbox App Console](https://www.dropbox.com/developers/apps) and click **Create app**.
2. Choose **Scoped access**, then **Full Dropbox**.
3. Name it. Names are shared across all of Dropbox, so something like "Parallax File Manager" plus your name works. Click **Create app**.
4. On the **Permissions** tab, tick these four and click **Submit**:
   - `files.metadata.read` and `files.metadata.write`
   - `files.content.read` and `files.content.write`
5. On the **Settings** tab:
   - Under **OAuth 2 › Redirect URIs**, add `http://localhost:47293/oauth`.
   - Leave **Allow public clients (Implicit Grant & PKCE)** set to **Allow**.
   - Copy the **App key**. You don't need the app secret.

A new app is in "Development" status, which lets up to 500 Dropbox accounts sign in. That's plenty for personal use. You'd only apply for production status to ship it more widely.

## OneDrive (Microsoft Entra app registration)

1. Go to [App registrations](https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade) in the Microsoft Entra admin center. If you have a personal Microsoft account, sign in with it; Microsoft creates a free directory for you if you don't have one.
2. Click **New registration**.
   - **Name:** Parallax
   - **Supported account types:** *Accounts in any organizational directory and personal Microsoft accounts*
   - **Redirect URI:** choose **Public client/native (mobile & desktop)** and enter `http://localhost:47293/oauth`
3. Click **Register**, then copy the **Application (client) ID** from the overview page.
4. Under **API permissions**, check that Microsoft Graph has `User.Read`, then click **Add a permission › Microsoft Graph › Delegated permissions** and add `Files.ReadWrite` and `offline_access`.

Personal accounts can sign in right away. Some workplaces don't let people approve new apps themselves; in that case an administrator has to allow Parallax for the organization.

## Putting the IDs in Parallax

Open `Sources/Parallax/Remote/CloudAuth.swift` and fill in:

```swift
enum CloudApps {
    static let dropboxAppKey = "your app key"
    static let oneDriveClientID = "your client ID"
```

Then build with `./build.sh`. To try IDs without editing the file, set `PARALLAX_DROPBOX_APP_KEY` or `PARALLAX_ONEDRIVE_CLIENT_ID` when you run Parallax.

## How sign-in works

1. In Parallax, choose **Add Server… › Dropbox…** (or OneDrive) and click **Sign In…**.
2. Parallax opens the service's own sign-in page in your browser and listens on `localhost:47293` for the answer.
3. After you approve, the browser comes back to that address and Parallax swaps the one-time code for tokens.
4. The long-lived refresh token goes in your login Keychain. Parallax gets a fresh short-lived access token from it whenever it needs one.

Removing the connection deletes the token. You can also revoke access from the service: in Dropbox under **Settings › Connected apps**, or for Microsoft at [account.microsoft.com/privacy/app-access](https://account.microsoft.com/privacy/app-access).
