# frozen_string_literal: true

require 'ostruct'
require 'time'

require_relative 'spec_helper'

load_lic_class('smelt.lic', 'Smelt')

RSpec.describe Smelt do
  let(:smelter) do
    Smelt.allocate.tap do |s|
      s.instance_variable_set(:@rod, 'stirring rod')
      s.instance_variable_set(:@bag, 'odaj')
      s.instance_variable_set(:@belt, nil)
    end
  end

  # The forge room Saelia smelted in on 2026-12-04, as its links list it.
  let(:forge_loot) do
    [
      OpenStruct.new(id: '77849', noun: 'bucket', name: 'large waste bucket'),
      OpenStruct.new(id: '77848', noun: 'fuel', name: 'pile of fuel'),
      OpenStruct.new(id: '77847', noun: 'cutter', name: 'ingot cutter'),
      OpenStruct.new(id: '77846', noun: 'crucible', name: 'granite crucible')
    ]
  end

  let(:held) { { 'stirring rod' => '8678372', 'flux' => '8678600', 'bellows' => '8678374', 'tongs' => '8678373', 'shovel' => '8678375' } }
  let(:sent) { [] }

  # Plays +replies+ to the bput calls in order, recording each command.
  def reply_with(*replies)
    allow(DRC).to receive(:bput) do |command, *_matches|
      sent << command
      replies.shift || 'roundtime'
    end
  end

  before do
    $room_loot = forge_loot
    allow(smelter).to receive(:swap_tool)
    allow(smelter).to receive(:waitrt?)
    allow(DRCI).to receive(:held_id) { |name| held[name] }
    Flags['smelt-done'] = nil
  end

  after { $room_loot = nil }

  it 'stirs the crucible by its room id with the rod by its id' do
    reply_with('You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372'])
  end

  it 'pours the flux by id into the crucible by id, then stirs' do
    reply_with('roundtime', 'You can only mix a crucible')
    smelter.work(:pour, 'flux')

    expect(sent).to eq(['pour #8678600 in #77846', 'stir #77846 with #8678372'])
  end

  it 'turns the crucible, pushes the bellows and shovels the fuel pile by id' do
    reply_with('clumps of molten metal', 'flickers and is unable to consume', 'needs more fuel', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372', 'turn #77846 with #8678372', 'push #8678374', 'push #77848 with #8678375'])
  end

  it 'pushes the fuel with the adjustable tongs when the setup has them' do
    reply_with('needs some more fuel', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373'])
  end

  # The command used to keep naming the tongs after swapping to the shovel.
  it 'retries the fuel with the shovel it swapped to when the tongs will not push' do
    reply_with('needs more fuel', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373', 'push #77848 with #8678375'])
  end

  it 'stops instead of looping when the shovel will not push the fuel either' do
    messages = []
    allow(DRC).to receive(:message) { |text| messages << text }
    reply_with('needs more fuel', 'think pushing that would have any effect', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373', 'push #77848 with #8678375'])
    expect(messages).to eq(['*** The shovel will not push the fuel either. Stopping the smelt; tend the forge by hand. ***'])
  end

  it 'stops at once when a plain shovel will not push the fuel' do
    allow(DRC).to receive(:message)
    reply_with('needs more fuel', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678375'])
  end

  it 'falls back to the nouns when the room has no links and the hands give no id' do
    $room_loot = []
    allow(DRCI).to receive(:held_id).and_return(nil)
    reply_with('roundtime', 'You can only mix a crucible')
    smelter.work(:pour, 'flux')

    expect(sent).to eq(['pour my flux in crucible', 'stir crucible with my stirring rod'])
  end

  it 'names the crucible by noun when the room has two' do
    $room_loot = forge_loot + [OpenStruct.new(id: '77850', noun: 'crucible', name: 'iron crucible')]
    reply_with('You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir crucible with #8678372'])
  end

  it 'stops when the smelting is done' do
    allow(DRC).to receive(:bput) do |command, *_|
      sent << command
      Flags['smelt-done'] = true
      'roundtime'
    end
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372'])
  end

  # Lines from Saelia's private forge, Crossing, 2026-12-04 and 2026-11-01.
  describe 'private forge rental' do
    let(:notice) { OpenStruct.new(id: '77841', noun: 'notice', name: 'prominent notice') }
    let(:expire_line) { '[It will expire Thu Dec  3 23:34:47 ET 2026.]' }
    let(:renewed) { '[Your private forge rental has been extended until Thu Dec  3 23:34:47 ET 2026.]' }
    let(:no_coin) do
      'You reach to make your mark, signaling your intent to extend your forge rental.  The sentry blocks your path, ' \
        'shaking her head.  "Costs 25704 Kronars.  I ain\'t got no runners helpin\' me, so you gotta hoof it yerself."'
    end
    let(:messages) { [] }

    # Plays +lines+ through the real bput matching: the first pattern a line
    # matches gives the returned text, as DRC.bput does.
    def game(*lines)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        line = lines.shift.to_s
        hit = patterns.flatten.lazy.map { |pat| line.match(pat.is_a?(Regexp) ? pat : /#{Regexp.escape(pat)}/i) }.find(&:itself)
        hit ? hit[0] : ''
      end
    end

    before do
      $room_loot = forge_loot + [notice]
      allow(DRC).to receive(:message) { |text| messages << text }
      # 04:30:47 UTC is 23:30:47 EST, four minutes before the notice's time.
      allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 4, 4, 30, 47))
    end

    after { XMLData.room_title = nil }

    it 'knows a private forge by its room title' do
      XMLData.room_title = '[[Crossing Forging Society, A Private Forge]]'
      expect(smelter.private_forge?).to be(true)
      XMLData.room_title = '[[Crossing Forging Society, Supplies]]'
      expect(smelter.private_forge?).to be(false)
    end

    it 'reads the notice by id and renews by id when under ten minutes are left' do
      game(expire_line, renewed)
      smelter.check_rental

      expect(sent).to eq(['read #77841', 'mark #77841'])
      expect(messages).to be_empty
    end

    it 'leaves a rental with ten minutes or more alone' do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 4, 4, 24, 47))
      game(expire_line)
      smelter.check_rental

      expect(sent).to eq(['read #77841'])
    end

    it 'reads the notice in EDT in the summer' do
      expect(smelter.rental_minutes_left('Sat Jul  4 12:00:00 ET 2026', Time.utc(2026, 7, 4, 15, 30))).to eq(30)
      expect(smelter.rental_minutes_left('Fri Dec  4 12:00:00 ET 2026', Time.utc(2026, 12, 4, 16, 30))).to eq(30)
    end

    it 'says so when the sentry wants coin the character does not carry' do
      game(no_coin)

      expect(smelter.renew_rental).to be(false)
      expect(messages).to eq(['*** Could not renew the private forge rental (not enough coin on hand). MARK NOTICE by hand before it runs out. ***'])
    end

    it 'does nothing when the notice can not be read' do
      game('I could not find what you were referring to.')
      smelter.check_rental

      expect(sent).to eq(['read #77841'])
    end

    it 'renews mid-smelt on the game warning, then keeps stirring' do
      Flags['smelt-rental-warning'] = ['[You have less than 10 minutes remaining.  If you wish to renew your rental, simply MARK NOTICE to signal the sentry.]']
      game('Roundtime: 12 sec.', renewed, 'You can only mix a crucible')
      smelter.work(:stir, 'stirring rod')

      expect(sent).to eq(['stir #77846 with #8678372', 'mark #77841', 'stir #77846 with #8678372'])
      expect(Flags['smelt-rental-warning']).to be_falsey
    end

    it 'matches the game warning line, not a player repeating it' do
      expect(Smelt::RENTAL_WARNING_PATTERN).to match('[You have less than 5 minutes remaining.  If you wish to renew your rental, simply MARK NOTICE to signal the sentry.]')
      expect(Smelt::RENTAL_WARNING_PATTERN).not_to match('Bob says, "[You have less than 5 minutes remaining.  If you wish to renew your rental"')
    end
  end
end
