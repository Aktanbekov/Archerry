import CoreMedia

/// Reading PCM out of sample buffers, for the shot detector.
public enum AudioSamples {
    /// Mixes an audio buffer down to mono floats and returns its sample rate,
    /// or nil for a buffer it cannot read. The microphone delivers 16-bit
    /// integers; decoded files deliver 32-bit floats. Channels may be
    /// interleaved in one buffer or split across several.
    public static func mono(from buffer: CMSampleBuffer, into output: inout [Float]) -> Double? {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        else { return nil }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard (isFloat && format.mBitsPerChannel == 32) || (!isFloat && format.mBitsPerChannel == 16)
        else { return nil }

        var needed = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: &needed, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil
        )
        guard needed > 0 else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: needed,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }
        let list = storage.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: needed,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let frames = CMSampleBufferGetNumSamples(buffer)
        let bytesPerSample = isFloat ? 4 : 2
        output.removeAll(keepingCapacity: true)
        output.append(contentsOf: repeatElement(0, count: frames))
        var channelCount = 0
        for audio in UnsafeMutableAudioBufferListPointer(list) {
            let channels = Int(audio.mNumberChannels)
            guard let data = audio.mData, channels > 0,
                  Int(audio.mDataByteSize) >= frames * channels * bytesPerSample
            else { continue }
            channelCount += channels
            if isFloat {
                let values = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    for channel in 0..<channels { output[frame] += values[frame * channels + channel] }
                }
            } else {
                let values = data.assumingMemoryBound(to: Int16.self)
                for frame in 0..<frames {
                    for channel in 0..<channels {
                        output[frame] += Float(values[frame * channels + channel]) / 32_768
                    }
                }
            }
        }
        guard channelCount > 0 else { return nil }
        let scale = 1 / Float(channelCount)
        for frame in 0..<frames { output[frame] *= scale }
        return format.mSampleRate
    }
}
