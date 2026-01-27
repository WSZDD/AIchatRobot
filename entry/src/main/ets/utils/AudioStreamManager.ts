import audio from '@ohos.multimedia.audio';

export class AudioStreamManager {
  private static instance: AudioStreamManager;
  private audioCapturer: audio.AudioCapturer | undefined;
  private audioRenderer: audio.AudioRenderer | undefined;

  private isRecording: boolean = false;

  private audioStreamInfo: audio.AudioStreamInfo = {
    samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
    channels: audio.AudioChannel.CHANNEL_1,
    sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
    encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
  };

  private audioCapturerInfo: audio.AudioCapturerInfo = {
    source: audio.SourceType.SOURCE_TYPE_MIC,
    capturerFlags: 0
  };

  private audioRendererInfo: audio.AudioRendererInfo = {
    // ✅ 修复警告：使用 MUSIC 替代 MEDIA
    usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
    rendererFlags: 0
  };

  private constructor() {}

  public static getInstance(): AudioStreamManager {
    if (!AudioStreamManager.instance) {
      AudioStreamManager.instance = new AudioStreamManager();
    }
    return AudioStreamManager.instance;
  }

  // ==========================================
  // 🎤 录音部分
  // ==========================================

  async startRecording(callback: (buffer: ArrayBuffer) => void) {
    if (this.isRecording) return;

    try {
      this.audioCapturer = await audio.createAudioCapturer({
        streamInfo: this.audioStreamInfo,
        capturerInfo: this.audioCapturerInfo
      });

      this.isRecording = true;

      this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
        if (this.isRecording && buffer.byteLength > 0) {
          callback(buffer);
        }
      });

      await this.audioCapturer.start();
      console.info('[Audio] Capturer Started');
    } catch (e) {
      console.error(`[Audio] Start Error: ${JSON.stringify(e)}`);
    }
  }

  async stopRecording() {
    this.isRecording = false;
    if (this.audioCapturer) {
      try {
        await this.audioCapturer.stop();
        await this.audioCapturer.release();
        this.audioCapturer = undefined;
        console.info('[Audio] Capturer Stopped');
      } catch (e) {
        console.error(`[Audio] Stop Error: ${JSON.stringify(e)}`);
      }
    }
  }

  // ==========================================
  // 🔊 播放部分
  // ==========================================

  async initRenderer() {
    if (this.audioRenderer) return;
    try {
      this.audioRenderer = await audio.createAudioRenderer({
        streamInfo: this.audioStreamInfo,
        rendererInfo: this.audioRendererInfo
      });
      await this.audioRenderer.start();
      console.info('[Audio] Renderer Ready');
    } catch (e) {
      console.error(`[Audio] Renderer Init Error: ${JSON.stringify(e)}`);
    }
  }

  async writeBuffer(buffer: ArrayBuffer) {
    if (!this.audioRenderer) {
      await this.initRenderer();
    }

    if (this.audioRenderer && this.audioRenderer.state === audio.AudioState.STATE_RUNNING) {
      try {
        // ✅ 修复警告：AudioRenderer write
        await this.audioRenderer.write(buffer);
      } catch (e) {
        // 忽略写入过快异常
      }
    }
  }
}

export const audioStreamManager = AudioStreamManager.getInstance();