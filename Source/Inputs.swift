import Foundation
let normal=["mp3","wav","m4a","wma","ogg","flac","ape","aiff","aac"]
// ALAC typically uses .m4a; the audio stream decides which codec is shown.
let additionalInputs=["alac","opus","wv","tta","caf","au","ac3","eac3",
    "dsf","dff","dsdiff","mpc","mp+","mpp","shn","amr","awb","tak","dts","dtshd"]
let inputFormats=normal+additionalInputs

private let finderTypes=Set(inputFormats).union(["aif","aifc","oga","wave","ec3"])
func acceptsAudio(_ url:URL)->Bool {
    guard url.isFileURL, finderTypes.contains(url.pathExtension.lowercased()) else{return false}
    return !url.hasDirectoryPath
}

// Finder may supply file-reference URLs rather than path URLs on open.
func quickAudioURL(_ url:URL)->URL? {
    guard url.isFileURL else{return nil}
    if acceptsAudio(url){return url}
    guard let path=(url as NSURL).filePathURL,acceptsAudio(path) else{return nil}
    return path
}
