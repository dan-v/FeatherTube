# Security

FeatherTube is unofficial. Google offers no sign-in for apps like it that gives access to Home, Watch Later and Premium's formats, so it uses the same kind of session a browser does. Google could turn that down at any time, and its terms may not allow it. Decide for yourself whether that's all right for your account.

## Signing in

- You sign in on Google's own page. The app adds no script to it and reads nothing you type. It looks at the page's address, to know which step you're at.
- The window shows the address it's at. It only goes to Google and YouTube, over HTTPS. A link that opens a new window goes to your browser.
- The page is in a private web view of its own, kept in memory, and is cleared when you finish or go back.
- At the end the app takes YouTube's cookies. Google's own, which cover the rest of your account, are never copied out of that web view.
- The app doesn't pretend to be another browser. If Google turns it down, it says so.

## The session

A YouTube session lets whoever holds it use YouTube as you, so treat it like a password.

- It's kept in your Mac's Keychain, on this Mac, and isn't synced to iCloud. A backup of your whole Mac, such as Time Machine, includes the Keychain in its encrypted form.
- It's sent to YouTube's own servers, over HTTPS, and to no one else. Redirects to other sites aren't followed.
- Some requests go through yt-dlp, which is part of the app. It gets the session in a file only your user account can read, in a private temporary folder. The file's path is on its command line, and the session never is. The folder is deleted when that run ends, when an idle helper stops (after eight minutes), when you sign out and when you quit. After a crash it's deleted at the next launch.
- It isn't in the app's logs, in Copy Details or in backups made in Settings.

Other software running as you may be able to read what the app has open, as with any browser.

## Signing out

**Settings ▸ Account ▸ Sign Out** deletes the session, and your account's lists from this Mac. What you watched here and your settings stay. It doesn't end the session at Google: to do that, find this Mac in [your devices](https://myaccount.google.com/device-activity) and sign it out there.

## Reporting a problem

Please [report it privately](https://github.com/dan-v/feathertube/security/advisories/new) rather than in a public issue. Never include your cookies.
