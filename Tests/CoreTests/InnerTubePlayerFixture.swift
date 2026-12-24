import Foundation
import Testing
import TubeCore

/// The answer recorded below, as a test changes it before it's read.
struct RecordedAnswer {
    static let videoID = "8jPQjjsBbIc"
    private(set) var root: [String: Any]
    init() throws { root = try #require(JSONSerialization.jsonObject(with: Data(innerTubePlayerFixture.utf8)) as? [String: Any]) }

    /// With one of its parts (`videoDetails`, say) changed, or added.
    func with(_ part: String, _ change: (inout [String: Any]) throws -> Void) rethrows -> RecordedAnswer {
        var copy = self, value = root[part] as? [String: Any] ?? [:]
        try change(&value)
        copy.root[part] = value
        return copy
    }
    func withFormats(_ change: (inout [[String: Any]]) throws -> Void) throws -> RecordedAnswer {
        try with("streamingData") { streaming in
            var formats = try #require(streaming["adaptiveFormats"] as? [[String: Any]])
            try change(&formats)
            streaming["adaptiveFormats"] = formats
        }
    }

    var data: Data { get throws { try JSONSerialization.data(withJSONObject: root) } }
    func video() throws -> InnerTubePlayer.Video? {
        if case .video(let video) = InnerTubePlayer.parse(try data, videoID: Self.videoID) { video } else { nil }
    }
    func miss(for id: String = videoID, solutions: PlayerChallenge.Solutions? = nil) throws -> InnerTubePlayer.Miss? {
        if case .miss(let miss) = InnerTubePlayer.parse(try data, videoID: id, solutions: solutions) { miss } else { nil }
    }
}

// A visionOS player response for a TED talk (8jPQjjsBbIc), recorded signed out and trimmed: ten of its formats, three caption
// tracks, three translation languages. Every URL's signature, address and session fields are replaced; no cookies or visitor ID.
let innerTubePlayerFixture = #"""
{
 "playabilityStatus": {
  "status": "OK",
  "playableInEmbed": true
 },
 "streamingData": {
  "expiresInSeconds": "21540",
  "adaptiveFormats": [
   {
    "itag": 136,
    "mimeType": "video/mp4; codecs=\"avc1.4D401F\"",
    "bitrate": 1969496,
    "width": 1280,
    "height": 720,
    "initRange": {
     "start": "0",
     "end": "739"
    },
    "indexRange": {
     "start": "740",
     "end": "2499"
    },
    "lastModified": "1766024252524906",
    "contentLength": "99903265",
    "quality": "hd720",
    "fps": 25,
    "qualityLabel": "720p",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 1079451,
    "approxDurationMs": "740400",
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=136&source=youtube&requiressl=yes&mime=video%2Fmp4&clen=99903265&dur=740.4&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 247,
    "mimeType": "video/webm; codecs=\"vp9\"",
    "bitrate": 1266658,
    "width": 1280,
    "height": 720,
    "initRange": {
     "start": "0",
     "end": "219"
    },
    "indexRange": {
     "start": "220",
     "end": "2772"
    },
    "lastModified": "1766024025261482",
    "contentLength": "88862434",
    "quality": "hd720",
    "fps": 25,
    "qualityLabel": "720p",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 960155,
    "colorInfo": {
     "primaries": "COLOR_PRIMARIES_BT709",
     "transferCharacteristics": "COLOR_TRANSFER_CHARACTERISTICS_BT709",
     "matrixCoefficients": "COLOR_MATRIX_COEFFICIENTS_BT709"
    },
    "approxDurationMs": "740400",
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=247&source=youtube&requiressl=yes&mime=video%2Fwebm&clen=88862434&dur=740.4&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 398,
    "mimeType": "video/mp4; codecs=\"av01.0.05M.08\"",
    "bitrate": 903840,
    "width": 1280,
    "height": 720,
    "initRange": {
     "start": "0",
     "end": "699"
    },
    "indexRange": {
     "start": "700",
     "end": "2459"
    },
    "lastModified": "1766022489340213",
    "contentLength": "50737518",
    "quality": "hd720",
    "fps": 25,
    "qualityLabel": "720p",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 548217,
    "colorInfo": {
     "primaries": "COLOR_PRIMARIES_BT709",
     "transferCharacteristics": "COLOR_TRANSFER_CHARACTERISTICS_BT709",
     "matrixCoefficients": "COLOR_MATRIX_COEFFICIENTS_BT709"
    },
    "approxDurationMs": "740400",
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=398&source=youtube&requiressl=yes&mime=video%2Fmp4&clen=50737518&dur=740.4&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 134,
    "mimeType": "video/mp4; codecs=\"avc1.4D401E\"",
    "bitrate": 380902,
    "width": 640,
    "height": 360,
    "initRange": {
     "start": "0",
     "end": "740"
    },
    "indexRange": {
     "start": "741",
     "end": "2500"
    },
    "lastModified": "1766024329351882",
    "contentLength": "21378523",
    "quality": "medium",
    "fps": 25,
    "qualityLabel": "360p",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 230994,
    "approxDurationMs": "740400",
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=134&source=youtube&requiressl=yes&mime=video%2Fmp4&clen=21378523&dur=740.4&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 160,
    "mimeType": "video/mp4; codecs=\"avc1.4D400C\"",
    "bitrate": 72975,
    "width": 256,
    "height": 144,
    "initRange": {
     "start": "0",
     "end": "738"
    },
    "indexRange": {
     "start": "739",
     "end": "2498"
    },
    "lastModified": "1766024190405300",
    "contentLength": "3962132",
    "quality": "tiny",
    "fps": 25,
    "qualityLabel": "144p",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 42810,
    "approxDurationMs": "740400",
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=160&source=youtube&requiressl=yes&mime=video%2Fmp4&clen=3962132&dur=740.4&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 139,
    "mimeType": "audio/mp4; codecs=\"mp4a.40.5\"",
    "bitrate": 50301,
    "initRange": {
     "start": "0",
     "end": "731"
    },
    "indexRange": {
     "start": "732",
     "end": "1663"
    },
    "lastModified": "1766021730246214",
    "contentLength": "4516432",
    "quality": "tiny",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 48791,
    "audioQuality": "AUDIO_QUALITY_LOW",
    "approxDurationMs": "740530",
    "audioSampleRate": "22050",
    "audioChannels": 2,
    "loudnessDb": -1.0900002,
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=139&source=youtube&requiressl=yes&mime=audio%2Fmp4&clen=4516432&dur=740.53&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 140,
    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
    "bitrate": 130808,
    "initRange": {
     "start": "0",
     "end": "722"
    },
    "indexRange": {
     "start": "723",
     "end": "1654"
    },
    "lastModified": "1766021240502872",
    "contentLength": "11984389",
    "quality": "tiny",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 129480,
    "audioQuality": "AUDIO_QUALITY_MEDIUM",
    "approxDurationMs": "740461",
    "audioSampleRate": "44100",
    "audioChannels": 2,
    "loudnessDb": -1.0900002,
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=140&source=youtube&requiressl=yes&mime=audio%2Fmp4&clen=11984389&dur=740.461&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 140,
    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
    "bitrate": 130808,
    "initRange": {
     "start": "0",
     "end": "722"
    },
    "indexRange": {
     "start": "723",
     "end": "1654"
    },
    "lastModified": "1766021488763895",
    "contentLength": "11984389",
    "quality": "tiny",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 129480,
    "audioQuality": "AUDIO_QUALITY_MEDIUM",
    "approxDurationMs": "740461",
    "audioSampleRate": "44100",
    "audioChannels": 2,
    "loudnessDb": -1.0900002,
    "isDrc": true,
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=140&source=youtube&requiressl=yes&mime=audio%2Fmp4&clen=11984389&dur=740.461&xtags=drc%3D1&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 251,
    "mimeType": "audio/webm; codecs=\"opus\"",
    "bitrate": 135214,
    "initRange": {
     "start": "0",
     "end": "258"
    },
    "indexRange": {
     "start": "259",
     "end": "1530"
    },
    "lastModified": "1766021230418472",
    "contentLength": "11354335",
    "quality": "tiny",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 122679,
    "audioQuality": "AUDIO_QUALITY_MEDIUM",
    "approxDurationMs": "740421",
    "audioSampleRate": "48000",
    "audioChannels": 2,
    "loudnessDb": -1.1000004,
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=251&source=youtube&requiressl=yes&mime=audio%2Fwebm&clen=11354335&dur=740.421&c=VISIONOS&sig=TEST"
   },
   {
    "itag": 251,
    "mimeType": "audio/webm; codecs=\"opus\"",
    "bitrate": 136217,
    "initRange": {
     "start": "0",
     "end": "258"
    },
    "indexRange": {
     "start": "259",
     "end": "1530"
    },
    "lastModified": "1766021701767239",
    "contentLength": "11358231",
    "quality": "tiny",
    "projectionType": "RECTANGULAR",
    "averageBitrate": 122721,
    "audioQuality": "AUDIO_QUALITY_MEDIUM",
    "approxDurationMs": "740421",
    "audioSampleRate": "48000",
    "audioChannels": 2,
    "loudnessDb": -1.1000004,
    "isDrc": true,
    "url": "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1794749388&id=o-TEST&itag=251&source=youtube&requiressl=yes&mime=audio%2Fwebm&clen=11358231&dur=740.421&xtags=drc%3D1&c=VISIONOS&sig=TEST"
   }
  ]
 },
 "captions": {
  "playerCaptionsTracklistRenderer": {
   "captionTracks": [
    {
     "name": {
      "runs": [
       {
        "text": "Arabic"
       }
      ]
     },
     "vssId": ".ar",
     "languageCode": "ar",
     "rtl": true,
     "isTranslatable": true,
     "trackName": "",
     "baseUrl": "https://www.youtube.com/api/timedtext?v=8jPQjjsBbIc&ei=TEST&caps=asr&xoaf=5&xosf=1&hl=en&ip=0.0.0.0&ipbits=0&expire=1794749388&sparams=ip,ipbits,expire,v,ei,caps,xoaf&signature=TEST&key=yt8&lang=ar"
    },
    {
     "name": {
      "runs": [
       {
        "text": "Chinese (Taiwan)"
       }
      ]
     },
     "vssId": ".zh-TW",
     "languageCode": "zh-TW",
     "isTranslatable": true,
     "trackName": "",
     "baseUrl": "https://www.youtube.com/api/timedtext?v=8jPQjjsBbIc&ei=TEST&caps=asr&xoaf=5&xosf=1&hl=en&ip=0.0.0.0&ipbits=0&expire=1794749388&sparams=ip,ipbits,expire,v,ei,caps,xoaf&signature=TEST&key=yt8&lang=zh-TW"
    },
    {
     "name": {
      "runs": [
       {
        "text": "English (auto-generated)"
       }
      ]
     },
     "vssId": "a.en",
     "languageCode": "en",
     "kind": "asr",
     "isTranslatable": true,
     "trackName": "",
     "baseUrl": "https://www.youtube.com/api/timedtext?v=8jPQjjsBbIc&ei=TEST&caps=asr&xoaf=5&xosf=1&hl=en&ip=0.0.0.0&ipbits=0&expire=1794749388&sparams=ip,ipbits,expire,v,ei,caps,xoaf&signature=TEST&key=yt8&kind=asr&lang=en"
    }
   ],
   "translationLanguages": [
    {
     "languageCode": "ar",
     "languageName": {
      "runs": [
       {
        "text": "Arabic"
       }
      ]
     }
    },
    {
     "languageCode": "en",
     "languageName": {
      "runs": [
       {
        "text": "English"
       }
      ]
     }
    },
    {
     "languageCode": "fr",
     "languageName": {
      "runs": [
       {
        "text": "French"
       }
      ]
     }
    }
   ]
  }
 },
 "videoDetails": {
  "videoId": "8jPQjjsBbIc",
  "title": "How to stay calm when you know you'll be stressed | Daniel Levitin | TED",
  "lengthSeconds": "740",
  "channelId": "UCAuUUnT6oDeKwE6v1NGQxug",
  "author": "TED",
  "viewCount": "20552278",
  "isLiveContent": false,
  "shortDescription": "Visit http://TED.com to get our entire library of TED Talks."
 },
 "storyboards": {
  "playerStoryboardSpecRenderer": {
   "spec": "https://i.ytimg.com/sb/8jPQjjsBbIc/storyboard3_L$L/$N.jpg?sqp=TEST|48#27#100#10#10#0#default#rs$TEST|79#45#150#10#10#5000#M$M#rs$TEST|159#90#150#5#5#5000#M$M#rs$TEST",
   "recommendedLevel": 2
  }
 }
}
"""#
