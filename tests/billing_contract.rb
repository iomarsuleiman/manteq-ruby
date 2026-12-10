# Runs the billing contract against a Manteq sandbox. Usage: ruby -Ilib tests/billing_contract.rb <base-url>
require "json"
require "manteq/billing"

m = Manteq::Client.new(api_key: "mq_test_ruby", base_url: ARGV[0], max_retries: 0)
billing = Manteq::Billing.new(m)
pay = { customer_name: "Mona", buyer_terms_accepted: true, card_number: "4242424242424242" }
mona = Manteq::BillingSubject.new(kind: "user", id: "rb_user_1", email: "mona@example.com", name: "Mona")
out = { before: billing.can?(mona, "exports") }
checkout = billing.checkout(mona, { price_id: "price_pro" })
out[:paid] = m.post_checkouts_by_id_pay(checkout["id"], body: pay.merge(customer_email: "mona@example.com"))["status"]
out[:after] = billing.can?(mona, "exports")
out[:customer] = billing.ensure_customer(mona)
2.times { billing.record_usage(mona, "api_calls", 2, "req_1") }
out[:portal] = billing.portal(mona)["url"]
out[:renamed] = billing.sync_profile(Manteq::BillingSubject.new(kind: "user", id: "rb_user_1", email: "mona@example.com", name: "Mona Adel"))["name"]
out[:unknown_org_seat] = billing.sync_seat(Manteq::BillingSubject.new(kind: "organization", id: "org_none", email: "o@example.com"), "rb_user_2", :add)

acme = Manteq::BillingSubject.new(kind: "organization", id: "rb_org_1", email: "billing@acme.example", name: "Acme")
team = billing.checkout(acme, { price_id: "price_team", quantity: 1 })
m.post_checkouts_by_id_pay(team["id"], body: pay.merge(customer_email: acme.email))
out[:team_subscriptions] = billing.subscriptions(acme)["data"].map { |s| s["status"] }
out[:seat_add] = billing.sync_seat(acme, "Rb_User_2", :add)
out[:seat_repeat] = billing.sync_seat(acme, "rb_user_2", :add)
out[:seat_remove] = billing.sync_seat(acme, "rb_user_2", :remove)
puts JSON.generate(out)
