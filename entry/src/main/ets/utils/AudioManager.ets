import audio from '@ohos.multimedia.audio';

export class AudioManager {
  private audioCapturer: audio.AudioCapturer | undefined = undefined;
  private audioRenderer: audio.AudioRenderer | undefined = undefined;
  private isRealDevice: boolean = false;
  private isPlaying: boolean = false;

  // 初始化方法
  async init(context: Context) {
    try {
      // 1. 配置播放器 (TTS 专用 22050Hz)
      let rendererOptions: audio.AudioRendererOptions = {
        streamInfo: {
          samplingRate: 22050,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        rendererInfo: {
          content: audio.ContentType.CONTENT_TYPE_SPEECH,
          usage: audio.StreamUsage.STREAM_USAGE_MEDIA,
          rendererFlags: 0
        }
      };
      this.audioRenderer = await audio.createAudioRenderer(rendererOptions);

      // 2. 配置录音器 (ASR 专用 16000Hz)
      let capturerOptions: audio.AudioCapturerOptions = {
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        capturerInfo: {
          source: audio.SourceType.SOURCE_TYPE_MIC,
          capturerFlags: 0
        }
      };
      this.audioCapturer = await audio.createAudioCapturer(capturerOptions);

      this.isRealDevice = true;
      console.info("Audio: 硬件初始化成功");
    } catch (e) {
      this.isRealDevice = false;
      console.warn("Audio: 初始化失败: " + JSON.stringify(e));
    }
  }

  // 🔊 播放音频流
  async play(buffer: ArrayBuffer) {
    if (!this.isRealDevice || !this.audioRenderer) return;
    try {
      if (this.audioRenderer.state !== audio.AudioState.STATE_RUNNING) {
        await this.audioRenderer.start();
      }
      await this.audioRenderer.write(buffer);
    } catch (e) {
      // ignore
    }
  }

  // 🛑 打断播放
  async stopPlayback() {
    if (!this.isRealDevice || !this.audioRenderer) return;
    try {
      if (this.audioRenderer.state === audio.AudioState.STATE_RUNNING ||
        this.audioRenderer.state === audio.AudioState.STATE_PAUSED) {
        await this.audioRenderer.pause();
        await this.audioRenderer.flush(); // 清空缓冲
      }
    } catch (e) {
      console.error(`Audio Stop Error: ${JSON.stringify(e)}`);
    }
  }

  // 🎤 开始录音
  async startRecording(onDataCallback: (buffer: ArrayBuffer) => void) {
    if (this.isRealDevice && this.audioCapturer) {
      try {
        await this.stopPlayback(); // 录音前先停止播放
        if (this.audioCapturer.state === audio.AudioState.STATE_STOPPED ||
          this.audioCapturer.state === audio.AudioState.STATE_PREPARED) {
          await this.audioCapturer.start();
        }
        this.audioCapturer.off('readData');
        this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
          if (buffer && buffer.byteLength > 0) {
            onDataCallback(buffer);
          }
        });
      } catch (e) {
        console.error(`Audio Record Error: ${JSON.stringify(e)}`);
      }
    }
  }

  // 🛑 停止录音
  async stopRecording() {
    if (this.isRealDevice && this.audioCapturer) {
      try {
        if (this.audioCapturer.state === audio.AudioState.STATE_RUNNING) {
          await this.audioCapturer.stop();
        }
        this.audioCapturer.off('readData');
      } catch (e) {}
    }
  }
}

export const audioManager = new AudioManager();