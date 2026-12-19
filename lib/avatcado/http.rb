# frozen_string_literal: true

module Avatcado
  # Pass a shared token to one or more requests. Cancellation is permanent.
  class Cancellation
    include Sensitive

    def initialize
      @mutex = Mutex.new
      @signal = ConditionVariable.new
      @cancelled = false
    end

    def cancel
      @mutex.synchronize do
        @cancelled = true
        @signal.broadcast
      end
      nil
    end

    def cancelled? = @mutex.synchronize { @cancelled }

    # Wait until cancellation or a retry deadline, whichever comes first.
    def wait(seconds)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      @mutex.synchronize do
        until @cancelled
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0
          @signal.wait(@mutex, remaining)
        end
        @cancelled
      end
    end
  end

  module HTTP
    # Authenticated HTTP request. A transport must never log this value.
    Request = Data.define(:method, :url, :headers, :body, :timeout, :cancellation) do
      include Sensitive
    end

    # A transport returns one status, a string-keyed header hash and a raw response body.
    Response = Data.define(:status, :headers, :body) do
      include Sensitive

      def initialize(status:, body:, headers: {})
        raise ArgumentError unless status.is_a?(Integer) && (100..599).cover?(status) && body.is_a?(String)
        raise ArgumentError unless headers.is_a?(Hash) && headers.all? { |k, v| k.is_a?(String) && v.is_a?(String) }
        copied = headers.to_h { |name, value| [name.dup.freeze, value.dup.freeze] }.freeze
        super(status:, headers: copied, body: body.dup.freeze)
      end
    end

    # One Net::HTTP session per request. No implicit retries, redirects or proxy discovery.
    class Transport
      # Net::HTTP can fail while inflating the body after the status arrived.
      READ_ERRORS = [IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError,
                     Net::HTTPBadResponse, (Zlib::Error if defined?(Zlib::Error))].compact.freeze
      private_constant :READ_ERRORS

      include Sensitive

      def call(request)
        uri = URI.parse(request.url)
        connection = Net::HTTP.new(uri.hostname, uri.port, nil)
        connection.use_ssl = uri.scheme == "https"
        connection.verify_mode = OpenSSL::SSL::VERIFY_PEER if connection.use_ssl?
        connection.open_timeout = connection.read_timeout = connection.write_timeout = request.timeout
        connection.max_retries = 0

        method = { "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post,
                   "PUT" => Net::HTTP::Put, "DELETE" => Net::HTTP::Delete }.fetch(request.method)
        # Net::HTTP accepts EOF before Content-Length by default. Older
        # versions need uncompressed bytes for the explicit length check.
        strict = connection.respond_to?(:ignore_eof=)
        connection.ignore_eof = false if strict
        headers = strict ? request.headers : request.headers.merge("Accept-Encoding" => "identity")
        message = method.new(uri.request_uri, headers)
        message.body = request.body unless request.body.nil?
        connection.start { |session| receive(session, message, strict) }
      end

      private

      def receive(session, message, strict)
        status = headers = nil
        body = String.new(encoding: Encoding::BINARY)
        begin
          session.request(message) do |reply|
            status = reply.code.to_i
            headers = reply.each_header.to_h
            length = headers["content-length"]
            if length && (!length.match?(/\A\d+\z/) || headers.key?("transfer-encoding"))
              raise InvalidResponseError
            end
            reply.read_body do |chunk|
              raise InvalidResponseError if body.bytesize + chunk.bytesize > Decoder::MAX_BYTES
              body << chunk
            end
            raise EOFError if !strict && length && length.to_i != body.bytesize
          end
        rescue *READ_ERRORS
          # Let Net::HTTP unwind before recovering the status. Rescuing
          # inside its block would trigger a second read of the broken body.
          raise unless headers && !status.between?(200, 299)
          body.clear
        end
        Response.new(status:, headers:, body:)
      end
    end
  end
end
