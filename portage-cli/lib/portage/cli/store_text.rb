require "uri"

module Portage
  module Cli
    # Text and links a store sent, made safe to print and pass on: a store's
    # reply is untrusted, and may be the wrong type altogether. Neither
    # method raises; anything unusable is nil.
    module StoreText
      MAX_LENGTH = 500

      module_function

      # @return [String, nil] one line with no control characters, so it
      #   can't move a terminal's cursor or fake another line of output.
      def line(value)
        return unless value.is_a?(String)

        text = value.scrub.gsub(/[[:cntrl:]\s]+/, " ").strip[0, MAX_LENGTH]
        text unless text.empty?
      end

      # @return [String, nil] an http(s) URL with a host and no credentials.
      def link(value)
        return unless value.is_a?(String) && value.valid_encoding?

        uri = URI.parse(value.strip)
        value.strip if uri.is_a?(URI::HTTP) && !uri.host.to_s.empty? && uri.userinfo.nil?
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
