# frozen_string_literal: true

require 'spec_helper'
require 'growthbook'

describe 'conditions' do
  context 'when condition keys have symbols' do
    it 'handles conditions with mixed symbol/string keys' do
      gb = Growthbook::Context.new(
        {
          attributes: {
            'id' => 5
          },
          features: {
            feature: {
              defaultValue: false,
              rules: [
                {
                  force: true,
                  condition: {
                    '$and' => [
                      {
                        # Using symbols for hash keys
                        id: { '$gt' => 4 }
                      },
                      {
                        id: { '$lt' => 10 }
                      }
                    ]
                  }
                }
              ]
            }
          }
        }
      )

      result = gb.eval_feature('feature')

      expect(result.on).to be(true)
    end
  end

  context 'with an explicit null attributeKey' do
    it 'does not fall back to the group attribute' do
      saved_groups = { 'g' => { 'type' => 'list', 'attributeKey' => 'id', 'values' => ['u'] } }
      condition = { '$savedGroup' => { 'id' => 'g', 'attributeKey' => nil } }
      expect(Growthbook::Conditions.eval_condition({ 'id' => 'u' }, condition, saved_groups)).to be(false)
      expect(Growthbook::Conditions.eval_condition({ 'id' => 'u' }, { '$savedGroup' => { 'id' => 'g' } }, saved_groups)).to be(true)
    end
  end

  context 'with a null literal condition' do
    it 'does not match NaN or infinity' do
      [Float::NAN, Float::INFINITY, -Float::INFINITY].each do |value|
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => nil })).to be(false)
      end
      expect(Growthbook::Conditions.eval_condition({ 'a' => nil }, { 'a' => nil })).to be(true)
      expect(Growthbook::Conditions.eval_condition({}, { 'a' => nil })).to be(true)
    end
  end

  context 'with numeric version operands' do
    it 'formats numbers like JavaScript' do
      expect(Growthbook::Conditions.eval_condition({ 'a' => 0.000002 }, { 'a' => { '$vgt' => 1.5 } })).to be(false)
      expect(Growthbook::Conditions.eval_condition({ 'a' => 0.000002 }, { 'a' => { '$vlt' => 1.5 } })).to be(true)
      { 1e21 => '1e+21', 1e20 => '100000000000000000000', 2.0 => '2', 1e-7 => '1e-7' }.each do |number, string|
        expect(Growthbook::Conditions.padded_version_string(number)).to eq(Growthbook::Conditions.padded_version_string(string))
      end
    end
  end

  context 'with array or object operands' do
    it 'never matches them, as JS compares by reference' do
      [[], [1], {}, { 'a' => 1 }].each do |value|
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$eq' => value } })).to be(false)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$ne' => value } })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$in' => [value] } })).to be(false)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$nin' => [value] } })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$ini' => [value] } })).to be(false)
      end
    end
  end

  context 'with integer and float values' do
    it 'compares numbers by value inside arrays and saved groups' do
      expect(Growthbook::Conditions.eval_condition({ 'a' => [1] }, { 'a' => { '$in' => [1.0] } })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'a' => [1.0] }, { 'a' => { '$nin' => [1] } })).to be(false)
      groups = { 'nums' => [1.0, 2] }
      expect(Growthbook::Conditions.eval_condition({ 'a' => [1] }, { 'a' => { '$inGroup' => 'nums' } }, groups)).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'a' => 2.0 }, { 'a' => { '$notInGroup' => 'nums' } }, groups)).to be(false)
    end

    it 'treats BigDecimal and Rational attributes as numbers' do
      [BigDecimal('150.5'), Rational(301, 2)].each do |value|
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$gt' => 100 } })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$lte' => 150.5 } })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => 150.5 })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$eq' => 150.5 } })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$ne' => 150.5 } })).to be(false)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$type' => 'number' } })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => [value] }, { 'a' => [150.5] })).to be(true)
        expect(Growthbook::Conditions.eval_condition({ 'a' => value }, { 'a' => { '$in' => [150.5] } })).to be(true)
      end
    end
  end

  context 'with a path through an array' do
    it 'indexes into the array like JS' do
      expect(Growthbook::Conditions.eval_condition({ 'tags' => %w[a b] }, { 'tags.1' => 'b' })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'tags' => %w[a b] }, { 'tags.length' => 2 })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'tags' => %w[a b] }, { 'tags.2' => { '$exists' => false } })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'tags' => %w[a b] }, { 'tags.01' => { '$exists' => false } })).to be(true)
    end
  end

  context 'with non-ASCII strings' do
    it 'orders them by UTF-16 code units like JS' do
      expect(Growthbook::Conditions.eval_condition({ 'a' => "\u{1F600}" }, { 'a' => { '$lt' => "\uFFFF" } })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'a' => "\uFFFF" }, { 'a' => { '$gt' => "\u{1F600}" } })).to be(true)
    end
  end

  context 'with a non-string regex pattern' do
    it 'does not match' do
      [1, nil, true, ['a'], { 'a' => 1 }].each do |pattern|
        expect(Growthbook::Conditions.eval_condition({ 'a' => '1' }, { 'a' => { '$regex' => pattern } })).to be(false)
        expect(Growthbook::Conditions.eval_condition({ 'a' => '1' }, { 'a' => { '$regexi' => pattern } })).to be(false)
      end
    end
  end

  context 'with a Symbol attribute' do
    it 'matches like the String it names' do
      expect(Growthbook::Conditions.eval_condition({ 'plan' => :pro }, { 'plan' => { '$in' => ['pro'] } })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'plan' => :pro }, { 'plan' => { '$regex' => '^pr' } })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'plan' => :pro }, { 'plan' => 'pro' })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'plan' => :pro }, { 'plan' => { '$type' => 'string' } })).to be(true)
      expect(Growthbook::Conditions.eval_condition({ 'plans' => %i[free pro] }, { 'plans' => { '$in' => ['pro'] } })).to be(true)
    end
  end

  context 'with Symbol keys in a nested attribute' do
    let(:attributes) { { 'company' => { plan: 'pro', seats: [{ role: 'admin' }] } } }

    it 'resolves dot paths like String keys' do
      expect(Growthbook::Conditions.eval_condition(attributes, { 'company.plan' => 'pro' })).to be(true)
      expect(Growthbook::Conditions.eval_condition(attributes, { 'company.plan' => { '$exists' => true } })).to be(true)
      expect(Growthbook::Conditions.eval_condition(attributes, { 'company.seats.0.role' => 'admin' })).to be(true)
      expect(Growthbook::Conditions.eval_condition(attributes, { 'company.seats' => { '$elemMatch' => { 'role' => 'admin' } } })).to be(true)
    end

    it 'prefers the String key when both are set' do
      both = { 'company' => { 'plan' => 'free', plan: 'pro' } }
      expect(Growthbook::Conditions.eval_condition(both, { 'company.plan' => 'free' })).to be(true)
    end
  end
end
