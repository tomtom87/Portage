require "uri"

require_relative "classifier"

module Portage
  module Cli
    # How much of what the shopper asked for an offer's own name says.
    #
    # A store's catalog search answers with its nearest match even when it
    # sells nothing of the kind: an electronics-parts shop answers "wireless
    # headphones" with a $1.49 speaker. Ranked on price alone, those come
    # first and bury the real thing, so Find ranks on this before price.
    #
    # Plain word matching: no model, no network, and it can't tell that a
    # "couch" is a "sofa". That is why it only ever orders offers and never
    # drops one.
    module Relevance
      # Words that say nothing about the product.
      FILLER = %w[a an and at by for from in of on or the to under with].freeze

      # What follows these in a title is what the product goes with, not what
      # it is: "Filter Basket for Espresso Machine".
      GOES_WITH = /\b(?:for|fits|compatible with|works with)\b/i

      module_function

      # @param query [String] what the shopper typed.
      # @param offer [Hash] Find's offer: `:title`, `:url` and `:store`.
      # @return [Rational] 0 to 1, the share of the query's words the offer's
      #   name covers. 1 for a query with nothing to match on, so price
      #   decides.
      def score(query, offer)
        wanted = words(query).uniq - FILLER
        return 1r if wanted.empty?

        name, goes_with = name_words(offer)
        # "Case for iPhone 15" is an iPhone 15 case, but "Basket for Espresso
        # Machine" is no espresso machine: the thing asked for has to be named
        # before the "for", or what follows counts half.
        aside = said?(thing(query), name) ? 1r : 1/2r
        wanted.sum { |word| credit(word, name, goes_with, aside) } / wanted.length
      end

      # @return [Boolean] whether the offer's name says everything asked for.
      def full?(query, offer) = score(query, offer) == 1

      def credit(word, name, goes_with, aside)
        return 1r if said?(word, name)

        said?(word, goes_with) ? aside : 0r
      end

      # What the query is after: its last word, before any "for" of its own.
      def thing(query) = (words(query.to_s.scrub.split(GOES_WITH, 2).first) - FILLER).last

      # @return [Array(Array<String>, Array<String>)] the words naming the
      #   product, and those saying what it goes with. The store's host is in
      #   the first, since burton.com doesn't put "Burton" in every title. So
      #   is the product page's slug, which often says what a brand name
      #   doesn't ("Crusher Evo" is at /products/crusher-evo-headphones), but
      #   only when the title doesn't say the product goes with something.
      def name_words(offer)
        title, goes_with = offer[:title].to_s.scrub.split(GOES_WITH, 2)
        uri = parse(offer[:url])
        slug = goes_with ? "" : uri&.path.to_s.split("/").last
        host = (parse(offer[:store]) || uri)&.host
        [words("#{title} #{slug} #{host}"), words(goes_with)]
      end

      # Digits and short words stay, unlike Classifier.tokenize's: "aa",
      # "usb c" and "iphone 15" depend on them.
      def words(text) = text.to_s.scrub.downcase.scan(/[\p{L}\p{M}\p{N}]+/)

      def said?(word, words) = !word.nil? && words.any? { |other| Classifier.word_match?(word, other) }

      def parse(url)
        URI.parse(url.to_s)
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
