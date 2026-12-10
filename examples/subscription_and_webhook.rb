require "manteq"

client = Manteq::Client.new(api_key: ENV.fetch("MANTEQ_API_KEY"))
checkout = client.post_checkouts(body: {
  mode: "subscription",
  amount: 19900,
  currency: "EGP",
  description: "Pro monthly plan",
  recurring: { interval: "month", interval_count: 1 }
})
puts "Checkout URL: #{checkout["url"]}"
valid = Manteq::Webhooks.verify(
  raw_body: '{"type":"subscription.activated"}',
  webhook_id: "msg_1",
  timestamp: Time.now.to_i.to_s,
  signature_header: "v1,sig",
  secret: ENV.fetch("MANTEQ_WEBHOOK_SECRET")
)
puts "Webhook valid: #{valid}"
