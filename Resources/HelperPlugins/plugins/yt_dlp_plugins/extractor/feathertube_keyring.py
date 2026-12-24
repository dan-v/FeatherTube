# Arc keeps Chrome's cookie format but its own Keychain item ("Arc Safe Storage"), and yt-dlp doesn't know Arc. The app
# reads an Arc profile as "chrome" and names the Keychain item here, through FEATHERTUBE_KEYRING, for that one run.
# Only names the app sets are accepted; with none set, nothing changes.
import os

_KEYRING = os.environ.get('FEATHERTUBE_KEYRING')

if _KEYRING in ('Arc',):
    from yt_dlp import cookies

    _settings = cookies._get_chromium_based_browser_settings

    def _with_keyring(browser_name):
        config = _settings(browser_name)
        config['keyring_name'] = _KEYRING
        return config

    cookies._get_chromium_based_browser_settings = _with_keyring
