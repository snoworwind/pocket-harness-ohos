// 一次 DSH attach 对应一个通道和一个独立的 libghostty-vt 屏幕。
// 不持有 IEC 进程句柄。断开时只丢弃待处理的回调，不能关闭或重启远端任务。
export interface AgentTerminalCommand {
  type: string;
  data?: string;
  cols?: number;
  rows?: number;
}

export interface AgentTerminalFrame {
  data: string;
  cols: number;
  rows: number;
  writable: boolean;
  initializing: boolean;
  more: boolean;
}

export class AgentTerminal {
  readonly key: string;
  private exchange: (key: string, command: AgentTerminalCommand) => Promise<string>;
  private receive?: (frame: AgentTerminalFrame) => void;
  private reading: boolean = false;
  private notified: boolean = false;
  private closed: boolean = false;

  constructor(key: string, exchange: (key: string, command: AgentTerminalCommand) => Promise<string>) {
    this.key = key;
    this.exchange = exchange;
  }

  start(receive: (frame: AgentTerminalFrame) => void): void {
    if (this.closed) return;
    this.receive = receive;
    // 快照的通知可能早于 ArkUI 挂载。
    this.wake();
  }

  wake(): void {
    if (this.closed || !this.receive) return;
    this.notified = true;
    if (!this.reading) this.read();
  }

  private async read(): Promise<void> {
    this.reading = true;
    try {
      while (!this.closed && this.notified) {
        this.notified = false;
        let text = await this.exchange(this.key, { type: 'read' });
        if (this.closed) return;
        // ArkWeb 可能对字符串再做一层 JSON 编码。
        if (text.startsWith('"')) text = JSON.parse(text) as string;
        if (!text || text === 'null') continue;
        const frame = JSON.parse(text) as AgentTerminalFrame;
        if (typeof frame.data !== 'string' || frame.data.length > 16384 ||
          !Number.isInteger(frame.cols) || frame.cols < 2 || frame.cols > 1024 ||
          !Number.isInteger(frame.rows) || frame.rows < 1 || frame.rows > 1024 ||
          typeof frame.writable !== 'boolean' || typeof frame.initializing !== 'boolean' ||
          typeof frame.more !== 'boolean') {
          throw new Error('Invalid terminal frame');
        }
        this.receive?.(frame);
        if (frame.more) this.notified = true;
      }
    } catch (error) {
      this.fail();
    } finally {
      this.reading = false;
    }
  }

  write(data: string): void {
    if (this.closed || !data) return;
    this.exchange(this.key, { type: 'write', data: data }).catch(() => this.fail());
  }

  resize(cols: number, rows: number): void {
    if (this.closed) return;
    this.exchange(this.key, { type: 'resize', cols: cols, rows: rows }).catch(() => this.fail());
  }

  private fail(): void {
    if (this.closed) return;
    this.exchange(this.key, { type: 'failed' }).catch(() => {});
    this.close();
  }

  close(): void {
    this.closed = true;
    this.receive = undefined;
  }
}
