# Auto captions: yt-dlp lists a machine translation of the spoken-language track into every language YouTube
# offers (about 150, each in 7 formats, each URL rebuilt with urlencode), and that is a quarter of a warm resolve's
# CPU. The app only offers the original-language track (the "-orig" key), so the translation list is trimmed to the
# spoken languages before yt-dlp walks it. Manual tracks are listed from captionTracks and are untouched.
from yt_dlp.extractor.youtube import YoutubeIE


def _trim(response):
    if not isinstance(response, dict):
        return
    renderer = (response.get('captions') or {}).get('playerCaptionsTracklistRenderer')
    if not isinstance(renderer, dict):
        return
    languages = renderer.get('translationLanguages')
    if not isinstance(languages, list):
        return
    spoken = {track.get('languageCode') for track in renderer.get('captionTracks') or []
              if isinstance(track, dict) and track.get('kind') == 'asr'}
    renderer['translationLanguages'] = [language for language in languages
                                        if isinstance(language, dict) and language.get('languageCode') in spoken]


def _walk(value, depth=0):
    if isinstance(value, dict):
        _trim(value)
    elif isinstance(value, (list, tuple)) and depth < 2:
        for item in value:
            _walk(item, depth + 1)


_extract_player_responses = getattr(YoutubeIE, '_extract_player_responses', None)

if _extract_player_responses is not None:
    def _trimmed_player_responses(self, *args, **kwargs):
        result = _extract_player_responses(self, *args, **kwargs)
        try:
            _walk(result)
        except Exception:
            pass
        return result

    YoutubeIE._extract_player_responses = _trimmed_player_responses


# What remains is still one translation per spoken language for every spoken track: on a dubbed video with 21
# originals that was about 1.5 MB of the reply (3,234 entries), piped, decoded, cached and persisted for a list
# the app reads one entry of. Only the "-orig" tracks' WebVTT leave the helper.
_real_extract = YoutubeIE._real_extract


def _original_captions_only(self, *args, **kwargs):
    info = _real_extract(self, *args, **kwargs)
    try:
        captions = info.get('automatic_captions') if isinstance(info, dict) else None
        if isinstance(captions, dict):
            info['automatic_captions'] = {
                key: [entry for entry in formats if isinstance(entry, dict) and entry.get('ext') == 'vtt']
                for key, formats in captions.items() if isinstance(key, str) and key.endswith('-orig') and isinstance(formats, list)
            }
    except Exception:
        pass
    return info


YoutubeIE._real_extract = _original_captions_only
