import audio from '@ohos.multimedia.audio';

export class AudioManager {
  private audioCapturer: audio.AudioCapturer | undefined = undefined;
  private audioRenderer: audio.AudioRenderer | undefined = undefined;
  private isRealDevice: boolean = false;

  // 初始化方法
  async init(context: Context) {
    try {
      // 1. 配置播放器参数
      let rendererOptions: audio.AudioRendererOptions = {
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        rendererInfo: {
          content: audio.ContentType.CONTENT_TYPE_SPEECH,
          usage: audio.StreamUsage.STREAM_USAGE_MUSIC, // 已修复废弃 API
          rendererFlags: 0
        }
      };

      // 创建播放器实例
      this.audioRenderer = await audio.createAudioRenderer(rendererOptions);
      // 启动播放器
      await this.audioRenderer.start();

      // 2. 配置录音器参数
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

      // 创建录音器实例
      this.audioCapturer = await audio.createAudioCapturer(capturerOptions);

      this.isRealDevice = true;
      console.info("Audio: 硬件初始化成功 (真机模式)");

    } catch (e) {
      this.isRealDevice = false;
      console.warn("Audio: 硬件初始化失败，切换为模拟器模式: " + JSON.stringify(e));
    }
  }

  // 🔊 播放音频流
  async writeBuffer(buffer: ArrayBuffer) {
    if (this.isRealDevice && this.audioRenderer) {
      try {
        // 增加状态检查：如果播放器不是运行状态，尝试启动
        if (this.audioRenderer.state !== audio.AudioState.STATE_RUNNING) {
          await this.audioRenderer.start();
        }
        await this.audioRenderer.write(buffer);
      } catch (e) {
        // 忽略写入过快或缓冲区满的错误
      }
    }
  }

  // 🎤 开始录音
  async startRecording(onDataCallback: (buffer: ArrayBuffer) => void) {
    if (this.isRealDevice && this.audioCapturer) {
      try {
        // 只有在停止状态下才需要 start，如果是运行状态直接用
        if (this.audioCapturer.state === audio.AudioState.STATE_STOPPED ||
          this.audioCapturer.state === audio.AudioState.STATE_PREPARED) {
          await this.audioCapturer.start();
        }

        // 先移除旧的监听，防止重复
        this.audioCapturer.off('readData');

        this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
          if (buffer && buffer.byteLength > 0) {
            onDataCallback(buffer);
          }
        });

      } catch (e) {
        console.error(`Audio: Start Record Error ${JSON.stringify(e)}`);
      }
    } else {
      console.warn("[模拟器] 无法录音");
    }
  }

  // 🛑 停止录音
  async stopRecording() {
    if (this.isRealDevice && this.audioCapturer) {
      try {
        // ✅ 修复点：AudioState 只有 STATE_RUNNING，没有 STATE_RECORDING
        if (this.audioCapturer.state === audio.AudioState.STATE_RUNNING) {
          await this.audioCapturer.stop();
        }
        // 停止后取消监听，避免后台占用
        this.audioCapturer.off('readData');
      } catch (e) {
        console.error(`Audio: Stop Record Error ${JSON.stringify(e)}`);
      }
    }
  }
}

// 导出单例
export const audioManager = new AudioManager();