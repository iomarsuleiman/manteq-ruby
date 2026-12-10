require_relative "../manteq"

module Manteq
  # Who pays: a user or an organization from your auth provider, keyed by the
  # provider's stable id. Build one only from an identity the provider verified
  # on the server, never from client input.
  BillingSubject = Struct.new(:kind, :id, :email, :name, keyword_init: true)

  # The provider-neutral billing contract shared by every Manteq SDK.
  class Billing
    LIVE_STATUSES = %w[active trialing past_due].freeze
    DEFAULT_REFERENCE = ->(kind, id) { kind == "organization" ? "org:#{id}" : id }

    def initialize(client, reference: DEFAULT_REFERENCE)
      @client = client
      @reference = reference
    end

    def reference(subject)
      @reference.call(subject.kind.to_s, subject.id.to_s)
    end

    def ensure_customer(subject)
      check!(subject)
      ref = reference(subject)
      @client.post_customers(body: { external_reference: ref, email: subject.email, name: subject.name }, idempotency_key: "customer:#{ref}:#{subject.email}")
    end

    # Pushes a profile change from the auth provider, creating the customer if needed.
    def sync_profile(subject)
      check!(subject)
      @client.post_customers_by_id(reference(subject), body: { email: subject.email, name: subject.name })
    rescue ApiError => e
      raise unless e.status == 404

      ensure_customer(subject)
    end

    # Hosted checkout. Grant access from verified webhooks or can?, never the success redirect.
    def checkout(subject, params)
      customer = ensure_customer(subject)
      @client.post_checkouts(body: params.merge(customer_email: customer["email"], customer_reference: reference(subject)))
    end

    def portal(subject, return_url: nil)
      customer = ensure_customer(subject)
      @client.post_customer_portal_sessions(body: { customer_id: customer["id"], return_url: return_url }.compact)
    end

    def subscriptions(subject, limit: nil)
      customer = ensure_customer(subject)
      @client.get_subscriptions(query: { customer_id: customer["id"], limit: limit })
    end

    def entitlements(subject)
      @client.get_customers_by_id_entitlements(reference(subject))
    end

    # True only when Manteq confirms access. Errors and outages deny.
    def can?(subject, feature)
      @client.post_entitlements_check(body: { customer_reference: reference(subject), feature: feature })["allowed"] == true
    rescue StandardError
      false
    end

    # Records usage once per event id. Reuse the same id on retries.
    def record_usage(subject, meter, quantity, event_id)
      customer = ensure_customer(subject)
      scoped = "#{customer['id']}:#{event_id}"
      @client.post_meter_events(body: { events: [{ meter: meter, event_id: scoped, customer_id: customer["id"], quantity: quantity }] }, idempotency_key: "usage:#{scoped}")
    end

    # Adds or releases a member's seat on the organization's live subscriptions
    # that have seats. Safe to repeat. Pass the provider's member id.
    def sync_seat(organization, member, action)
      raise ArgumentError, "A seat needs the member's provider id." if member.to_s.strip.empty?
      raise ArgumentError, "action must be :add or :remove" unless %i[add remove].include?(action.to_sym)

      result = { "changed" => [], "skipped" => [] }
      begin
        customer = @client.get_customers_by_id(reference(organization))
      rescue ApiError => e
        return result if e.status == 404

        raise
      end
      who = member.strip.downcase # the API stores assignees trimmed and lowercased
      (@client.get_subscriptions(query: { customer_id: customer["id"], limit: 100 })["data"] || []).each do |sub|
        next unless LIVE_STATUSES.include?(sub["status"])

        begin
          seats = @client.get_subscriptions_by_id_seats(sub["id"], query: { assignee: member })
        rescue ApiError => e
          raise unless [400, 404, 409].include?(e.status)

          result["skipped"] << sub["id"]
          next
        end
        if seats["limit"].to_i.zero?
          result["skipped"] << sub["id"]
          next
        end
        held = (seats["data"] || []).select { |s| s["assignee"] == who && s["released_at"].nil? }
        if action.to_sym == :add && held.empty?
          @client.post_subscriptions_by_id_seats(sub["id"], body: { assignee: member }, idempotency_key: "seat:#{sub['id']}:#{member}:add")
          result["changed"] << sub["id"]
        end
        next unless action.to_sym == :remove && held.any?

        held.each { |seat| @client.delete_subscriptions_by_id_seats_by_seatid(sub["id"], seat["id"]) }
        result["changed"] << sub["id"]
      end
      result
    end

    private

    def check!(subject)
      ok = %w[user organization].include?(subject.kind.to_s) && !subject.id.to_s.strip.empty? && subject.email.to_s.include?("@")
      raise ArgumentError, "A billing subject needs a kind, a provider id and an email." unless ok
    end
  end
end
