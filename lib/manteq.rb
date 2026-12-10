require "json"
require "net/http"
require "securerandom"
require "time"
require "uri"
require_relative "manteq/webhooks"

module Manteq
  SDK_NAME = "manteq-ruby"
  SDK_VERSION = "0.1.0"
  API_VERSION = "2026-11-23"
  DEFAULT_BASE_URL = "https://manteq.wareed.io"
  MAX_RESPONSE_BYTES = 10 * 1024 * 1024
  MAX_RETRY_WAIT_SECONDS = 30.0

  class ApiError < StandardError
    attr_reader :status, :code, :param, :request_id, :retry_after_seconds

    def initialize(status, code, message, param = nil, request_id = nil, retry_after_seconds = nil)
      super(message)
      @status = status
      @code = code
      @param = param
      @request_id = request_id
      @retry_after_seconds = retry_after_seconds
    end
  end

  class Client
    def initialize(api_key:, base_url: DEFAULT_BASE_URL, api_version: API_VERSION, timeout: 30, max_retries: 2)
      raise ArgumentError, "Manteq SDK requires an api_key" if api_key.nil? || api_key.strip.empty?
      @api_key = api_key
      @base_url = validate_base_url(base_url)
      @api_version = api_version
      @timeout = timeout
      @max_retries = [[max_retries.to_i, 0].max, 3].min
    end

    def request(method, path, body: nil, idempotency_key: nil, organization_id: nil)
      uri = URI("#{@base_url}/api/v1#{path}")
      idem = method == "POST" ? (idempotency_key || SecureRandom.uuid) : nil
      (@max_retries + 1).times do |attempt|
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = @timeout
        http.read_timeout = @timeout
        req = case method
              when "GET" then Net::HTTP::Get.new(uri)
              when "POST" then Net::HTTP::Post.new(uri)
              when "DELETE" then Net::HTTP::Delete.new(uri)
              else raise ArgumentError, "Unsupported HTTP method: #{method}"
              end
        req["Authorization"] = "Bearer #{@api_key}"
        req["Manteq-Version"] = @api_version
        req["Manteq-SDK"] = "#{SDK_NAME}/#{SDK_VERSION}"
        req["Accept"] = "application/json"
        req["Manteq-Organization-Id"] = organization_id if organization_id && !organization_id.empty?
        if method == "POST"
          req["Content-Type"] = "application/json"
          req["Idempotency-Key"] = idem
          req.body = JSON.generate(body || {})
        end
        status = 0
        raw_body = +""
        retry_after = nil
        http.request(req) do |res|
          status = res.code.to_i
          retry_after = parse_retry_after(res["retry-after"])
          next if (status == 429 || status >= 500) && attempt < @max_retries && (retry_after.nil? || retry_after <= MAX_RETRY_WAIT_SECONDS)
          res.read_body do |chunk|
            if raw_body.bytesize + chunk.bytesize > MAX_RESPONSE_BYTES
              raise ApiError.new(status > 0 ? status : 502, "response_too_large", "Manteq API response exceeded #{MAX_RESPONSE_BYTES} bytes")
            end
            raw_body << chunk
          end
        end
        if (status == 429 || status >= 500) && attempt < @max_retries && (retry_after.nil? || retry_after <= MAX_RETRY_WAIT_SECONDS)
          sleep(retry_after || (0.15 * (2**attempt)))
          next
        end
        raise ApiError.new(status, "redirect_not_allowed", "Unexpected redirect (#{status})") if status >= 300 && status < 400
        data = {}
        if !raw_body.empty?
          begin
            parsed = JSON.parse(raw_body)
            data = parsed.is_a?(Hash) ? parsed : {}
          rescue JSON::ParserError
            raise ApiError.new(status, "invalid_response", "Manteq API returned invalid JSON") if status < 400
            data = {}
          end
        end
        if status >= 400
          err = data["error"].is_a?(Hash) ? data["error"] : {}
          raise ApiError.new(
            status,
            err["code"] || "api_error",
            err["message"] || "Manteq API error (#{status})",
            err["param"],
            err["request_id"],
            retry_after&.ceil
          )
        end
        return data
      end
      raise ApiError.new(500, "api_error", "Manteq API request exhausted retries")
    end

    def post_checkouts(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/checkouts", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_checkouts_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/checkouts/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_checkouts_by_id_pay(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/checkouts/#{encode_segment(id)}/pay", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_products(idempotency_key: nil, organization_id: nil)
      request("GET", "/products", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_products(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/products", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_products_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/products/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_coupons(idempotency_key: nil, organization_id: nil)
      request("GET", "/coupons", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_coupons(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/coupons", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_meters(idempotency_key: nil, organization_id: nil)
      request("GET", "/meters", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_meters(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/meters", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_meter_events(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/meter-events", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_pricing_tables_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/pricing-tables/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_orders(query: {}, idempotency_key: nil, organization_id: nil)
      request("GET", with_query("/orders", query), body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_orders_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/orders/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_orders_by_id_refunds(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/orders/#{encode_segment(id)}/refunds", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_orders_by_id_refunds(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/orders/#{encode_segment(id)}/refunds", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_customer_portal_sessions(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/customer-portal-sessions", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_customers(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/customers", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_customers_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/customers/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_customers_by_id(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/customers/#{encode_segment(id)}", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def delete_customers_by_id(id, idempotency_key: nil, organization_id: nil)
      request("DELETE", "/customers/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_customers_by_id_credits(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/customers/#{encode_segment(id)}/credits", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_customers_by_id_credits(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/customers/#{encode_segment(id)}/credits", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_customers_by_id_unit_credits(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/customers/#{encode_segment(id)}/unit-credits", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_customers_by_id_unit_credits(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/customers/#{encode_segment(id)}/unit-credits", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_customers_by_id_entitlements(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/customers/#{encode_segment(id)}/entitlements", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_embed_origins(idempotency_key: nil, organization_id: nil)
      request("GET", "/embed/origins", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_embed_origins(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/embed/origins", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_embed_origins_by_id_verify(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/embed/origins/#{encode_segment(id)}/verify", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_embed_origins_by_id_revoke(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/embed/origins/#{encode_segment(id)}/revoke", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_checkouts_by_id_embed_session(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/checkouts/#{encode_segment(id)}/embed-session", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_events(query: {}, idempotency_key: nil, organization_id: nil)
      request("GET", with_query("/events", query), body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_events_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/events/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_events_by_id_redeliver(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/events/#{encode_segment(id)}/redeliver", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_events_schema(idempotency_key: nil, organization_id: nil)
      request("GET", "/events/schema", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_licenses(query: {}, idempotency_key: nil, organization_id: nil)
      request("GET", with_query("/licenses", query), body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_licenses_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/licenses/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_licenses_by_id_revoke(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/licenses/#{encode_segment(id)}/revoke", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_licenses_by_id_restore(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/licenses/#{encode_segment(id)}/restore", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_licenses_validate(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/licenses/validate", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_licenses_activate(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/licenses/activate", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_licenses_deactivate(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/licenses/deactivate", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_features(idempotency_key: nil, organization_id: nil)
      request("GET", "/features", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_features(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/features", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_entitlements_check(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/entitlements/check", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_entitlements_overrides(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/entitlements/overrides", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_subscriptions(query: {}, idempotency_key: nil, organization_id: nil)
      request("GET", with_query("/subscriptions", query), body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_subscriptions_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/subscriptions/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_cancel(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/cancel", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_resume(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/resume", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_pause(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/pause", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_unpause(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/unpause", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_change_preview(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/change-preview", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_change(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/change", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_payment_method_update_session(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/payment-method-update-session", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_subscriptions_by_id_invoices(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/subscriptions/#{encode_segment(id)}/invoices", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_subscriptions_by_id_seats(id, query: {}, idempotency_key: nil, organization_id: nil)
      request("GET", with_query("/subscriptions/#{encode_segment(id)}/seats", query), body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_subscriptions_by_id_seats(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/subscriptions/#{encode_segment(id)}/seats", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def delete_subscriptions_by_id_seats_by_seatid(id, seatId, idempotency_key: nil, organization_id: nil)
      request("DELETE", "/subscriptions/#{encode_segment(id)}/seats/#{encode_segment(seatId)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_invoices_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/invoices/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_organizations(query: {}, idempotency_key: nil, organization_id: nil)
      request("GET", with_query("/organizations", query), body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_organizations(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/organizations", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_organizations_by_id(id, idempotency_key: nil, organization_id: nil)
      request("GET", "/organizations/#{encode_segment(id)}", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_organizations_by_id_claim_link(id, body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/organizations/#{encode_segment(id)}/claim-link", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_onboarding_sessions(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/onboarding-sessions", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_verification(idempotency_key: nil, organization_id: nil)
      request("GET", "/verification", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def post_verification_profile(body: {}, idempotency_key: nil, organization_id: nil)
      request("POST", "/verification/profile", body: body, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_payouts(idempotency_key: nil, organization_id: nil)
      request("GET", "/payouts", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_payout_account(idempotency_key: nil, organization_id: nil)
      request("GET", "/payout-account", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_legal(idempotency_key: nil, organization_id: nil)
      request("GET", "/legal", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    def get_versions(idempotency_key: nil, organization_id: nil)
      request("GET", "/versions", body: nil, idempotency_key: idempotency_key, organization_id: organization_id)
    end

    private

    def parse_retry_after(header)
      return nil if header.nil?
      s = header.to_s.strip
      return nil if s.empty?
      return s.to_i.to_f if s.match?(/\A\d+\z/)
      [Time.httpdate(s) - Time.now, 0.0].max
    rescue ArgumentError
      nil
    end

    def validate_base_url(raw)
      u = URI.parse(raw.to_s.strip)
      raise ArgumentError, "base_url must be a valid https URL" unless %w[https http].include?(u.scheme) && u.host && !u.host.empty?
      raise ArgumentError, "base_url must not contain credentials, query, or fragment" if u.userinfo || u.query || u.fragment
      if u.scheme == "http" && !%w[localhost 127.0.0.1 ::1].include?(u.host.downcase)
        raise ArgumentError, "base_url must use https outside localhost"
      end
      raw.to_s.strip.sub(%r{/+$}, "")
    end

    def encode_segment(value)
      s = value.to_s
      raise ArgumentError, "Invalid path parameter" if s.empty? || s == "." || s == ".."
      URI.encode_www_form_component(s).gsub("+", "%20")
    end

    def with_query(path, query)
      clean = (query || {}).compact.reject { |_, v| v.to_s.empty? }
      clean.empty? ? path : "#{path}?#{URI.encode_www_form(clean)}"
    end
  end
end
