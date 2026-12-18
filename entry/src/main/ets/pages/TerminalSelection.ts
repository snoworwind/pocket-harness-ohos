// Inclusive indices always point to the leading cell, even when handles cross.
export class TerminalSelection {
  start: number = 0;
  end: number = 0;
  left: boolean = false;
  private frame: DataView;
  private cols: number;
  private size: number;
  private stride: number;

  constructor(buffer: ArrayBuffer, cols: number, stride: number) {
    this.frame = new DataView(buffer);
    this.cols = cols;
    this.stride = stride;
    this.size = buffer.byteLength / stride;
  }

  width(i: number): number {
    return (i + 1) % this.cols !== 0 && this.frame.getUint8(i * this.stride + 13) === 2 ? 2 : 1;
  }

  lead(index: number): number {
    const i = Math.max(0, Math.min(index, this.size - 1));
    return i % this.cols > 0 && this.width(i - 1) === 2 ? i - 1 : i;
  }

  charAt(i: number): string {
    const code = this.frame.getUint32(i * this.stride, true);
    return code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
  }

  active(): number { return this.left ? this.start : this.end; }

  move(index: number): void {
    const fixed = this.left ? this.end : this.start;
    const next = this.lead(index);
    this.start = Math.min(next, fixed);
    this.end = Math.max(next, fixed);
    if (next !== fixed) this.left = next < fixed;
  }

  step(direction: number): void {
    const i = this.active();
    this.move(i + (direction < 0 ? -1 : this.width(i)));
  }

  private token(i: number): boolean {
    return /^[^\s'"`<>|;,()\[\]{}]$/.test(this.charAt(i));
  }

  // First cell, byte 14: Ghostty's wrap flag, never inferred from line length.
  private wraps(i: number): boolean {
    const row = i - i % this.cols;
    return row + this.cols < this.size && this.frame.getUint8(row * this.stride + 14) === 1;
  }

  word(index: number): void {
    this.start = this.lead(index);
    this.end = this.start;
    this.left = false;
    if (!this.token(this.start)) return;
    while (this.start > 0) {
      if (this.start % this.cols === 0 && !this.wraps(this.start - 1)) break;
      let prev = this.lead(this.start - 1);
      if (this.start % this.cols === 0 && !this.charAt(prev) && this.width(this.start) === 2) {
        prev = this.lead(prev - 1);
      }
      if (!this.token(prev)) break;
      this.start = prev;
    }
    while (this.end + this.width(this.end) < this.size) {
      let next = this.end + this.width(this.end);
      if (next % this.cols === 0 && !this.wraps(this.end)) break;
      if ((next + 1) % this.cols === 0 && !this.charAt(next) && this.wraps(next) && this.width(next + 1) === 2) next++;
      if (!this.token(next)) break;
      this.end = next;
    }
  }

  expand(screen: boolean): void {
    this.start = screen ? 0 : this.start - this.start % this.cols;
    this.end = this.lead(screen ? this.size - 1 : this.end - this.end % this.cols + this.cols - 1);
    while (this.start > 0 && this.wraps(this.start - 1)) this.start -= this.cols;
    while (this.wraps(this.end)) this.end = this.lead(this.end - this.end % this.cols + 2 * this.cols - 1);
    while (this.end > this.start && !this.charAt(this.end).trim()) this.end = this.lead(this.end - 1);
  }

  text(): string {
    // A cleared row can contain both empty cells and literal spaces. Keep
    // indentation and interior spacing, but never copy padding at the right.
    let line = '';
    let padding = 0;
    const lines: string[] = [];
    for (let i = this.start; i <= this.end; i += this.width(i)) {
      const ch = this.charAt(i);
      if (ch) { line += ' '.repeat(padding) + ch; padding = 0; } else { padding++; }
      if (i === this.end || ((i + this.width(i)) % this.cols === 0 && !this.wraps(i))) {
        lines.push(line.trimEnd());
        line = '';
        padding = 0;
      } else if ((i + this.width(i)) % this.cols === 0) {
        // A wide character may have left a spacer at the right margin.
        padding = 0;
      }
    }
    while (lines.length && lines[lines.length - 1] === '') lines.pop();
    return lines.join('\n');
  }
}
