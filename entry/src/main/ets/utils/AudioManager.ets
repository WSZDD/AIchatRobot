import audio from '@ohos.multimedia.audio';

export class AudioManager {
  private audioCapturer: audio.AudioCapturer | undefined = undefined;
  private audioRenderer: audio.AudioRenderer | undefined = undefined;
  private isRealDevice: boolean = false;

  async init(context: Context) {
    try {
      // 1. 配置播放器参数 (AudioRendererOptions)
      let rendererOptions: audio.AudioRendererOptions = {
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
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

      // 创建播放器实例
      this.audioRenderer = await audio.createAudioRenderer(rendererOptions);
      await this.audioRenderer.start();

      // 2. 配置录音器参数 (AudioCapturerOptions)
      let capturerOptions: audio.AudioCapturerOptions = {
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        capturerInfo: {
          // API 10 标准写法: source
          source: audio.SourceType.SOURCE_TYPE_MIC,
          capturerFlags: 0
        }
      };

      // 创建录音器实例
      this.audioCapturer = await audio.createAudioCapturer(capturerOptions);

      this.isRealDevice = true;
      console.info("Audio: 硬件初始化成功 (真机模式)");

    } catch (e) {
      this.isRealDevice = false;
      console.warn("Audio: 硬件初始化失败，切换为模拟器模式 (Mock Mode): " + JSON.stringify(e));
    }
  }

  // 播放音频流
  async play(buffer: ArrayBuffer) {
    if (this.isRealDevice && this.audioRenderer) {
      try {
        await this.audioRenderer.write(buffer);
      } catch (e) {
        console.error("Audio: 播放失败");
      }
    } else {
      console.info(`[模拟器] 假装正在播放音频... 长度: ${buffer.byteLength}`);
    }
  }

  // 开始录音
  async startRecording(onDataCallback: (buffer: ArrayBuffer) => void) {
    if (this.isRealDevice && this.audioCapturer) {
      this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
        onDataCallback(buffer);
      });
      await this.audioCapturer.start();
    } else {
      console.warn("[模拟器] 无法录音，请使用 sendMockAudio 读取文件");
    }
  }

  // 停止录音
  async stopRecording() {
    if (this.isRealDevice && this.audioCapturer) {
      await this.audioCapturer.stop();
      this.audioCapturer.off('readData');
    }
  }
}

// 导出单例
export const audioManager = new AudioManager();