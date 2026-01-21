import socket from '@ohos.net.socket';
import util from '@ohos.util';
import promptAction from '@ohos.promptAction';
import { BusinessError } from '@ohos.base';
import { audioManager } from '../utils/AudioManager';

// 定义消息结构
interface ChatMessage {
  text: string;
  type: 'user' | 'ai';
  timestamp?: number;
  streaming?: boolean; // ✨ 新增：标记是否正在流式输出中
}

@Entry
@Component
struct Index {
  // =============================================================
  // ⚠️【必填】请修改为你开发板屏幕上显示的真实 IP
  private serverIp: string = '10.1.112.53';
  private serverPort: number = 8765;
  // =============================================================

  @State messages: Array<ChatMessage> = [];
  @State isConnected: boolean = false;
  @State statusText: string = "等待连接...";

  // === 输入栏状态 ===
  @State inputText: string = "";
  @State isVoiceMode: boolean = false;

  // === 🎙️ 录音与交互状态 ===
  @State isRecording: boolean = false;
  @State isCanceling: boolean = false;
  private startY: number = 0;
  private recordingStartTime: number = 0;

  // === 🌊 流式处理专用 ===
  private textDecoder: util.TextDecoder | null = null;

  scroller: Scroller = new Scroller();
  private tcpSocket: socket.TCPSocket | null = null;
  private heartbeatTimer: number = -1;
  private reconnectTimer: number = -1;

  aboutToAppear() {
    this.appendMessage("ai", "👋 你好！我是你的端侧智能助手。");
    // 初始化录音管理器
    audioManager.init(getContext(this));
    // 初始化解码器，开启流模式
    this.textDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    this.connectServer();
  }

  aboutToDisappear() {
    this.stopHeartbeat();
    if (this.reconnectTimer !== -1) clearTimeout(this.reconnectTimer);
    if (this.tcpSocket) {
      try {
        this.tcpSocket.close();
      } catch (e) {
      }
    }
  }

  // === 连接逻辑 ===
  connectServer() {
    if (this.isConnected) return;
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }

    this.statusText = "正在连接...";

    try {
      if (this.tcpSocket) {
        this.tcpSocket.close();
      }

      this.tcpSocket = socket.constructTCPSocketInstance();
      this.initTcpListeners();

      let netAddress: socket.NetAddress = {
        address: this.serverIp,
        port: this.serverPort,
        family: 1
      };

      let connectOptions: socket.TCPConnectOptions = {
        address: netAddress,
        timeout: 6000
      };

      this.tcpSocket.connect(connectOptions, (err: BusinessError) => {
        if (err) {
          console.error("TCP Connect Failed: " + JSON.stringify(err));
          if (!this.isConnected) {
            this.statusText = "连接失败";
            this.scheduleReconnect();
          }
          return;
        }
        console.info("TCP 连接成功");
        this.isConnected = true;
        this.statusText = "已连接边缘节点";
        this.startHeartbeat();
      });

    } catch (e) {
      console.error("Create Socket Error: " + JSON.stringify(e));
      this.scheduleReconnect();
    }
  }

  scheduleReconnect() {
    this.isConnected = false;
    this.statusText = "连接断开，3秒后重连...";
    this.stopHeartbeat();
    if (this.reconnectTimer === -1) {
      this.reconnectTimer = setTimeout(() => {
        this.reconnectTimer = -1;
        this.connectServer();
      }, 3000);
    }
  }

  // === 👂 监听逻辑 (流式核心) ===
  initTcpListeners() {
    if (!this.tcpSocket) return;

    this.tcpSocket.on('message', (value: socket.SocketMessageInfo) => {
      // ... (前面的连接状态判断保持不变)

      let buffer = value.message as ArrayBuffer;

      try {
        let chunk = this.textDecoder?.decodeWithStream(new Uint8Array(buffer), { stream: true });

        if (chunk) {
          // ✨【核心修改】检测是否包含结束标记
          if (chunk.includes("[END]")) {
            // 1. 去掉标记，剩下的内容上屏
            let realText = chunk.replace("[END]", "");
            if (realText.length > 0) {
              this.updateStreamingMessage(realText);
            }
            // 2. ✨ 关闭光标动画
            this.finishStreamingMessage();
          } else {
            // 普通内容，直接上屏
            this.updateStreamingMessage(chunk);
          }
        }
      } catch (e) {
        // ...
      }
    });

    this.tcpSocket.on('close', () => {
      this.scheduleReconnect();
    });

    this.tcpSocket.on('error', () => {
      this.scheduleReconnect();
    });
  }

  // 结束流式输出状态（隐藏光标）
  finishStreamingMessage() {
    if (this.messages.length === 0) return;

    const lastIndex = this.messages.length - 1;
    const lastMsg = this.messages[lastIndex];

    // 只有当最后一条是 AI 消息，且正在流式输出时才处理
    if (lastMsg.type === 'ai' && lastMsg.streaming) {
      // 📝 重新赋值对象以触发 UI 刷新
      this.messages[lastIndex] = {
        text: lastMsg.text,
        type: 'ai',
        timestamp: lastMsg.timestamp,
        streaming: false // ❌ 关掉流式状态，蓝色光标消失
      };
    }
  }

  // 简单的启发式判断是否为文本 (过滤掉音频杂音)
  isTextContent(str: string): boolean {
    // 如果包含大量乱码或控制字符，可能不是文本
    // 这里简单判断：如果是空串，或者是 JSON，或者是普通文本
    return true;
  }

  // ✨✨✨ 流式更新 UI 的核心函数 ✨✨✨
  updateStreamingMessage(chunk: string) {
    if (this.messages.length === 0) {
      this.appendMessage("ai", chunk, true);
      return;
    }

    const lastIndex = this.messages.length - 1;
    const lastMsg = this.messages[lastIndex];

    // 如果最后一条是用户的，或者最后一条 AI 消息已经结束流式(如果有结束标记的话)
    // 这里我们假设只要收到新文本，且上一条是 AI 的，就追加
    if (lastMsg.type === 'ai') {
      // 📝 必须重新赋值对象，才能触发 ArkUI 的状态刷新
      let newText = lastMsg.text + chunk;

      // 可以在这里判断结束标记，例如 "[DONE]"
      let isStillStreaming = true;

      this.messages[lastIndex] = {
        text: newText,
        type: 'ai',
        timestamp: lastMsg.timestamp,
        streaming: isStillStreaming
      };
    } else {
      // 如果上一条是用户的，说明这是 AI 回复的开头
      this.appendMessage("ai", chunk, true);
    }

    // 自动滚动到底部
    this.scroller.scrollEdge(Edge.Bottom);
  }

  startHeartbeat() {
    this.stopHeartbeat();
    this.heartbeatTimer = setInterval(() => {
      if (this.isConnected && this.tcpSocket) {
        this.tcpSocket.send({ data: "ping" }).catch(() => {});
      } else {
        this.stopHeartbeat();
      }
    }, 30000);
  }

  stopHeartbeat() {
    if (this.heartbeatTimer !== -1) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = -1;
    }
  }

  // === 发送逻辑 ===
  sendTextMessage() {
    if (!this.isConnected || !this.tcpSocket) {
      promptAction.showToast({ message: '等待连接...' });
      return;
    }
    if (this.inputText.trim() === "") return;

    // 1. 上屏用户消息
    this.appendMessage("user", this.inputText);

    // 2. 停止上一条 AI 消息的流式状态 (如果还没停)
    this.stopLastMessageStreaming();

    // 3. 发送
    this.tcpSocket.send({ data: this.inputText });
    this.inputText = "";
  }

  // 辅助：强制停止上一条消息的光标闪烁
  stopLastMessageStreaming() {
    if (this.messages.length > 0) {
      let lastIndex = this.messages.length - 1;
      if (this.messages[lastIndex].type === 'ai') {
        this.messages[lastIndex].streaming = false;
      }
    }
  }

  handleVoiceTouch(event: TouchEvent) {
    if (!this.isConnected) return;

    if (event.type === TouchType.Down) {
      this.isRecording = true;
      this.isCanceling = false;
      this.startY = event.touches[0].screenY;

      // 停止上一次的流式光标
      this.stopLastMessageStreaming();

      audioManager.startRecording((buffer: ArrayBuffer) => {
        if (this.isConnected && this.tcpSocket && !this.isCanceling) {
          this.tcpSocket.send({ data: buffer });
        }
      });
    }
    else if (event.type === TouchType.Move) {
      let currentY = event.touches[0].screenY;
      if (this.startY - currentY > 50) this.isCanceling = true;
      else this.isCanceling = false;
    }
    else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      audioManager.stopRecording();
      this.isRecording = false;
      this.isCanceling = false;
    }
  }

  appendMessage(type: 'user' | 'ai', text: string, streaming: boolean = false) {
    this.messages.push({
      text: text,
      type: type,
      timestamp: new Date().getTime(),
      streaming: streaming
    });
    setTimeout(() => { this.scroller.scrollEdge(Edge.Bottom); }, 100);
  }

  // === UI 构建 ===
  @Builder CustomTitleBar() {
    Row() {
      Column() {
        Text("端边协同 AI")
          .fontSize(18).fontWeight(FontWeight.Medium).fontColor('#182431')
        Row() {
          Circle({ width: 8, height: 8 })
            .fill(this.isConnected ? '#007DFF' : '#FFC107')
            .margin({ right: 5 })
          Text(this.statusText).fontSize(12).fontColor('#999999')
        }.margin({ top: 2 })
      }.alignItems(HorizontalAlign.Start)
      Blank()
    }
    .width('100%').padding(15)
    .backgroundColor('#FFFFFF')
    .shadow({ radius: 5, color: '#05000000', offsetY: 2 })
    .zIndex(100)
  }

  @Builder MessageItem(msg: ChatMessage) {
    Row() {
      if (msg.type === 'user') {
        Blank()
        Row() {
          Text(msg.text).fontColor(Color.White).fontSize(16).lineHeight(24)
        }
        .padding(12)
        .backgroundColor('#007DFF')
        .borderRadius({ topLeft: 12, topRight: 12, bottomLeft: 12, bottomRight: 2 })
        .margin({ right: 15, left: 60 })
      } else {
        // AI 消息
        Row() {
          Text() {
            Span(msg.text)
            // ✨ 光标动效：如果是流式输出中，显示一个闪烁的光标
            if (msg.streaming) {
              Span(" ▋")
                .fontColor('#007DFF')
                .fontWeight(FontWeight.Bold)
            }
          }
          .fontColor('#182431').fontSize(16).lineHeight(24)
        }
        .padding(12)
        .backgroundColor(Color.White)
        .borderRadius({ topLeft: 12, topRight: 12, bottomLeft: 2, bottomRight: 12 })
        .margin({ left: 15, right: 60 })
        .shadow({ radius: 2, color: '#1a000000', offsetY: 1 })
        Blank()
      }
    }
    .width('100%').padding({ top: 10, bottom: 10 }).alignItems(VerticalAlign.Top)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.CustomTitleBar()

        // 消息列表
        Column() {
          List({ scroller: this.scroller }) {
            ForEach(this.messages, (msg: ChatMessage) => {
              ListItem() { this.MessageItem(msg) }
            })
          }
          .width('100%').height('100%')
        }
        .layoutWeight(1).backgroundColor('#F1F3F5').padding({ bottom: 10 })

        // 底部输入区
        Row() {
          Button({ type: ButtonType.Circle, stateEffect: true }) {
            Text(this.isVoiceMode ? "⌨️" : "🎙️").fontSize(22)
          }
          .width(36).height(36).backgroundColor(Color.Transparent)
          .fontColor('#182431').margin({ right: 10 })
          .onClick(() => { this.isVoiceMode = !this.isVoiceMode; })

          if (this.isVoiceMode) {
            Button(this.isCanceling ? "松开手指 取消发送" : (this.isRecording ? "松开 结束" : "按住 说话"))
              .layoutWeight(1).height(40)
              .backgroundColor(this.isCanceling ? '#FF5252' : (this.isRecording ? '#E0E0E0' : '#FFFFFF'))
              .fontColor(this.isCanceling ? Color.White : '#182431')
              .type(ButtonType.Normal).borderRadius(20)
              .shadow(this.isRecording ?
                ({ radius: 0 } as ShadowOptions) :
                ({ radius: 2, color: '#1a000000', offsetY: 1 } as ShadowOptions)
              )
              .onTouch((event: TouchEvent) => { this.handleVoiceTouch(event); })
          } else {
            TextInput({ text: this.inputText, placeholder: '请输入...' })
              .layoutWeight(1).height(40).backgroundColor('#FFFFFF')
              .borderRadius(20).enterKeyType(EnterKeyType.Send)
              .onChange((value) => { this.inputText = value; })
              .onSubmit(() => this.sendTextMessage())
          }

          if (!this.isVoiceMode && this.inputText.length > 0) {
            Button("发送")
              .height(32).backgroundColor('#007DFF').fontColor('#FFFFFF')
              .fontSize(14).margin({ left: 10 })
              .onClick(() => this.sendTextMessage())
          }
        }
        .width('100%').padding({ left: 10, right: 10, top: 10, bottom: 20 })
        .backgroundColor('#F9F9F9').border({ width: { top: 1 }, color: '#EDEFEF' })
      }.width('100%').height('100%')

      // 录音时的弹窗指示器
      if (this.isRecording) {
        Column() {
          Text(this.isCanceling ? "↩️" : "🎙️").fontSize(50).fontColor(this.isCanceling ? '#FF5252' : Color.White).margin({ bottom: 20 })
          Text(this.isCanceling ? "松开手指，取消发送" : "手指上滑，取消发送")
            .fontColor(this.isCanceling ? '#FF5252' : Color.White)
            .fontSize(14)
        }
        .width(180).height(180).backgroundColor('rgba(0,0,0,0.6)')
        .borderRadius(16).justifyContent(FlexAlign.Center)
        .position({ x: '50%', y: '40%' }).translate({ x: '-50%' }).zIndex(200)
      }
    }
  }
}