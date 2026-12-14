/**
 * 记录列表的 LazyForEach 数据源，按需挂载可见卡片，避免几百杯记录一次性建树卡顿。
 */
import { Shot } from './Model';

export class ShotDataSource implements IDataSource {
  private items: Shot[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): Shot {
    return this.items[index];
  }

  reload(next: Shot[]): void {
    this.items = next.slice();
    this.listeners.forEach((listener: DataChangeListener) => {
      listener.onDataReloaded();
    });
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx: number = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }
}
