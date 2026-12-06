/// 只识别订阅中的说明项，避免把「香港低流量」等正常节点误删。
/// 同一串也作为 mihomo 的 `exclude-filter` 下发，而 mihomo 用 Go 的 RE2：
/// 不能用 `(?:...)` 这类 Perl 扩展，所以这里只用普通分组。
const subscriptionInfoPattern =
    r'^[^A-Za-z0-9一-鿿]*(剩余流量|剩余用量|已用流量|总流量|流量剩余|流量已用|流量重置|'
    r'套餐到期|套餐剩余|到期时间|到期日期|过期时间|有效期|重置时间|下次重置|'
    r'官网地址|官方网站|官方通知|订阅地址|更新订阅|订阅更新|'
    r'(remaining[ -]*(traffic|data)|traffic[ -]*remaining|plan[ -]*expires?|expiry|reset[ -]*time)([ :：]|$))';

final _subscriptionInfoName = RegExp(subscriptionInfoPattern, caseSensitive: false);

bool isSubscriptionInfoName(Object? name) => name is String && _subscriptionInfoName.hasMatch(name.trim());

/// 节点源的下载不依赖已丢弃的机场组，也不通过尚未加载自身的动态出口。
Map<String, Object?> subscriptionProxyProvider(Map<String, Object?> spec) => {
  ...spec,
  if (spec.containsKey('proxy')) 'proxy': 'DIRECT',
};
