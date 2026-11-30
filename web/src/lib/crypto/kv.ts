// A small key-value store for this device's encryption state: IndexedDB in
// the browser, a Map in tests. Values must be structured-cloneable
// (Uint8Array, CryptoKey, plain objects).

export interface KV {
  get<T>(key: string): Promise<T | undefined>;
  set(key: string, value: unknown): Promise<void>;
  delete(key: string): Promise<void>;
  /** All entries whose key starts with `prefix`, sorted by key. */
  entries<T>(prefix: string): Promise<[string, T][]>;
  /** Deletes every key starting with `prefix`. */
  clear(prefix: string): Promise<void>;
}

export class MemoryKV implements KV {
  readonly map = new Map<string, unknown>();
  async get<T>(key: string) {
    return this.map.get(key) as T | undefined;
  }
  async set(key: string, value: unknown) {
    this.map.set(key, value);
  }
  async delete(key: string) {
    this.map.delete(key);
  }
  async entries<T>(prefix: string) {
    return [...this.map.entries()]
      .filter(([k]) => k.startsWith(prefix))
      .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)) as [string, T][];
  }
  async clear(prefix: string) {
    for (const k of [...this.map.keys()]) if (k.startsWith(prefix)) this.map.delete(k);
  }
}

const DB_NAME = "breuer-e2ee";
const STORE = "kv";

function req<T>(r: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}

export class IndexedDbKV implements KV {
  private db: Promise<IDBDatabase>;

  constructor() {
    this.db = new Promise((resolve, reject) => {
      const open = indexedDB.open(DB_NAME, 1);
      open.onupgradeneeded = () => open.result.createObjectStore(STORE);
      open.onsuccess = () => resolve(open.result);
      open.onerror = () => reject(open.error);
    });
  }

  private async store(mode: IDBTransactionMode) {
    return (await this.db).transaction(STORE, mode).objectStore(STORE);
  }

  async get<T>(key: string) {
    return (await req((await this.store("readonly")).get(key))) as T | undefined;
  }
  async set(key: string, value: unknown) {
    await req((await this.store("readwrite")).put(value, key));
  }
  async delete(key: string) {
    await req((await this.store("readwrite")).delete(key));
  }
  async entries<T>(prefix: string) {
    const store = await this.store("readonly");
    const range = IDBKeyRange.bound(prefix, prefix + "￿");
    const [keys, values] = await Promise.all([req(store.getAllKeys(range)), req(store.getAll(range))]);
    return keys.map((k, i) => [String(k), values[i] as T] as [string, T]);
  }
  async clear(prefix: string) {
    await req((await this.store("readwrite")).delete(IDBKeyRange.bound(prefix, prefix + "￿")));
  }
}
