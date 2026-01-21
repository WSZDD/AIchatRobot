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
}

interface ServerResponse {
  type: string;
  content: string;
}

@Entry
@Component
struct Index {
  // =============================================================
  // ⚠️【必填】请修改为你开发板屏幕上显示的真实 IP
  private serverIp: string = '10.1.112.62';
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

  scroller: Scroller = new Scroller();

  // TCP Socket 对象
  private tcpSocket: socket.TCPSocket | null = null;

  private heartbeatTimer: number = -1;
  private reconnectTimer: number = -1;

  aboutToAppear() {
    this.appendMessage("ai", "👋 你好！我是你的智能助手。");
    // 初始化录音管理器
    audioManager.init(getContext(this));
    this.connectServer();
  }

  aboutToDisappear() {
    this.stopHeartbeat();
    if (this.reconnectTimer !== -1) clearTimeout(this.reconnectTimer);
    if (this.tcpSocket) {
      // 捕获关闭时的潜在异常
      try {
        this.tcpSocket.close();
      } catch (e) {
      }
    }
  }

  // === 连接逻辑 (API 10 适配版) ===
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

      // 1. 创建 Socket 实例
      this.tcpSocket = socket.constructTCPSocketInstance();

      // 2. 绑定监听 (注意：API 10 没有 'connect' 事件，只能在这里绑 message/close/error)
      this.initTcpListeners();

      // 3. 构造连接参数 (API 10/11 标准结构)
      let netAddress: socket.NetAddress = {
        address: this.serverIp,
        port: this.serverPort,
        family: 1
      };

      let connectOptions: socket.TCPConnectOptions = {
        address: netAddress,
        timeout: 6000
      };

      // 4. 发起连接
      this.tcpSocket.connect(connectOptions, (err: BusinessError) => {
        if (err) {
          console.error("TCP Connect Failed: " + JSON.stringify(err));
          // 如果连接失败，statusText 不要覆盖成 "已连接"
          if (!this.isConnected) {
            this.statusText = "连接失败";
            this.scheduleReconnect();
          }
          return;
        }

        // ✅ API 10 必须在这里处理连接成功
        console.info("TCP 连接成功 (Callback)");
        this.isConnected = true;
        this.statusText = "已连接边缘节点";
        this.appendMessage("ai", "✅ 已连接到服务端");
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

  // === 监听逻辑 ===
  initTcpListeners() {
    if (!this.tcpSocket) return;

    // 监听消息
    this.tcpSocket.on('message', (value: socket.SocketMessageInfo) => {
      // 双重保险：收到消息说明连接肯定通了
      if (!this.isConnected) {
        this.isConnected = true;
        this.statusText = "在线";
        this.startHeartbeat();
      }

      let buffer = value.message as ArrayBuffer;

      try {
        let textDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
        let str = textDecoder.decodeWithStream(new Uint8Array(buffer));

        if (str.trim().startsWith('{')) {
          let data = JSON.parse(str) as ServerResponse;
          if (data.type === 'text_reply') this.appendMessage("ai", data.content);
          else if (data.type === 'info') promptAction.showToast({ message: data.content });
        } else {
          audioManager.play(buffer);
        }
      } catch (e) {
        // 如果解析文本失败，当作音频处理
        audioManager.play(buffer);
      }
    });

    // 监听关闭
    this.tcpSocket.on('close', () => {
      console.info("TCP Socket Closed");
      this.scheduleReconnect();
    });

    // 监听错误
    this.tcpSocket.on('error', () => {
      console.error("TCP Socket Error");
      this.scheduleReconnect();
    });
  }

  startHeartbeat() {
    this.stopHeartbeat();
    this.heartbeatTimer = setInterval(() => {
      if (this.isConnected && this.tcpSocket) {
        // 发送心跳包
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

  // === 发送文字 ===
  sendTextMessage() {
    if (!this.isConnected || !this.tcpSocket) {
      promptAction.showToast({ message: '正在等待连接...' });
      return;
    }
    if (this.inputText.trim() === "") return;
    this.appendMessage("user", this.inputText);

    this.tcpSocket.send({ data: this.inputText }, (err: BusinessError) => {
      if (err) {
        promptAction.showToast({ message: '发送失败' });
      }
    });
    this.inputText = "";
  }

  // === 发送测试音频 ===
  async sendMockAudio() {
    if (!this.isConnected || !this.tcpSocket) {
      promptAction.showToast({ message: '请先等待连接成功' });
      return;
    }
    try {
      this.appendMessage("user", "📝 [测试] 发送 test_16k.wav");
      let context = getContext(this);

      // 1. 获取文件数据
      let fileData = await context.resourceManager.getRawFileContent('test_16k.wav');

      let dataToSend: ArrayBuffer;
      if (fileData.byteLength > 44) {
        dataToSend = fileData.buffer.slice(44);
      } else {
        // 🛠️ 修复点：使用 slice(0) 解决 ArrayBuffer 类型不兼容
        dataToSend = fileData.buffer.slice(0);
      }

      // 发送
      this.tcpSocket.send({ data: dataToSend });

    } catch (e) {
      promptAction.showToast({ message: '⚠️ 发送失败: 未找到 test_16k.wav' });
    }
  }

  // === 按住说话逻辑 ===
  handleVoiceTouch(event: TouchEvent) {
    if (!this.isConnected) {
      promptAction.showToast({ message: '正在连接服务器...' });
      return;
    }

    if (event.type === TouchType.Down) {
      this.isRecording = true;
      this.isCanceling = false;
      this.startY = event.touches[0].screenY;
      this.recordingStartTime = new Date().getTime();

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

  appendMessage(type: 'user' | 'ai', text: string) {
    this.messages.push({ text: text, type: type, timestamp: new Date().getTime() });
    setTimeout(() => { this.scroller.scrollEdge(Edge.Bottom); }, 100);
  }

  // === UI 构建 ===
  @Builder CustomTitleBar() {
    Row() {
      Column() {
        Text("端边协同助理")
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
    .width('100%').padding({ left: 15, right: 15, top: 10, bottom: 10 })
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
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor('#007DFF')
        .borderRadius({ topLeft: 12, topRight: 12, bottomLeft: 12, bottomRight: 2 })
        .margin({ right: 15, left: 60 })
      } else {
        Row() {
          Text(msg.text).fontColor('#182431').fontSize(16).lineHeight(24)
        }
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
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
        Column() {
          List({ scroller: this.scroller }) {
            ForEach(this.messages, (msg: ChatMessage) => {
              ListItem() { this.MessageItem(msg) }
            })
          }
          .width('100%').height('100%')
        }
        .layoutWeight(1).backgroundColor('#F1F3F5').padding({ bottom: 10 })

        // 底部输入栏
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
            // 🛠️ 【修复重点】显式指定 ShadowOptions 类型，适配 API 10/11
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
          } else {
            Button({ type: ButtonType.Circle, stateEffect: true }) {
              Text("➕").fontSize(24)
            }
            .width(36).height(36).backgroundColor(Color.Transparent)
            .fontColor('#182431').margin({ left: 10 })
            .bindMenu([
              { value: '发送测试音频 (test_16k.wav)', action: () => { this.sendMockAudio(); } },
              { value: '清空聊天记录', action: () => { this.messages = []; } }
            ])
          }
        }
        .width('100%').padding({ left: 10, right: 10, top: 10, bottom: 20 })
        .backgroundColor('#F9F9F9').border({ width: { top: 1 }, color: '#EDEFEF' })
      }.width('100%').height('100%')

      if (this.isRecording) {
        Column() {
          if (this.isCanceling) {
            Text("↩️").fontSize(50).fontColor('#FF5252').margin({ bottom: 20 })
          } else {
            Text("🎙️").fontSize(50).fontColor(Color.White).margin({ bottom: 20 })
          }
          Text(this.isCanceling ? "松开手指，取消发送" : "手指上滑，取消发送")
            .fontColor(this.isCanceling ? '#FF5252' : Color.White)
            .fontSize(14)
            .fontWeight(FontWeight.Regular)
            .backgroundColor(this.isCanceling ? Color.Transparent : '#00000000')
        }
        .width(180)
        .height(180)
        .backgroundColor('rgba(0,0,0,0.6)')
        .borderRadius(16)
        .justifyContent(FlexAlign.Center)
        .position({ x: '50%', y: '40%' })
        .translate({ x: '-50%' })
        .zIndex(200)
      }
    }
  }
}