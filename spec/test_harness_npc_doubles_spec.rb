# frozen_string_literal: true

# Pins the shared doubles for lich-5's DRRoom.unignored_npcs and
# CreatureInstance#matches? (lich-5 #1817) and the Creature roster's status
# filters, so specs that lean on them get the behavior the harness comments
# promise.
RSpec.describe 'test harness NPC doubles' do
  describe 'DRRoom.unignored_npcs' do
    it 'drops every NPC whose noun is an entry and keeps duplicates of the rest' do
      DRRoom.npcs = %w[goblin goblin rat rat]
      expect(DRRoom.unignored_npcs(['rat'])).to eq(%w[goblin goblin])
    end

    # Guards the double's contract: lich-5 itself would return ['leopard'] here,
    # because this roster matches DRRoom.npcs. Specs that need the full-name
    # rule stub unignored_npcs; don't upgrade the double to emulate it.
    it 'applies the noun rule only, ignoring a full-name entry' do
      DRRoom.npcs = %w[leopard leopard]
      Lich::DragonRealms::Creature._set_room(
        [Lich::DragonRealms::CreatureInstance.new(1, 'leopard', 'a spectral white leopard'),
         Lich::DragonRealms::CreatureInstance.new(2, 'leopard', 'a sinewy leopard')]
      )
      expect(DRRoom.unignored_npcs(['spectral white leopard'])).to eq(%w[leopard leopard])
    end

    it 'treats nil, a bare string and symbols like lich-5 does' do
      DRRoom.npcs = %w[goblin rat]
      expect(DRRoom.unignored_npcs(nil)).to eq(%w[goblin rat])
      expect(DRRoom.unignored_npcs('rat')).to eq(%w[goblin])
      expect(DRRoom.unignored_npcs([nil, :goblin])).to eq(%w[rat])
    end

    it 'returns a new array, leaving DRRoom.npcs and the ignore list untouched' do
      DRRoom.npcs = %w[goblin rat]
      ignored = ['rat']
      result = DRRoom.unignored_npcs(ignored)
      result << 'troll'
      expect(DRRoom.npcs).to eq(%w[goblin rat])
      expect(ignored).to eq(['rat'])
    end

    it 'returns [] for an empty room' do
      expect(DRRoom.unignored_npcs(['rat'])).to eq([])
    end
  end

  describe Lich::DragonRealms::CreatureInstance do
    let(:leopard) { described_class.new(7, 'leopard', 'a spectral white leopard with luminous blue eyes') }

    it 'exposes id, noun and name' do
      expect([leopard.id, leopard.noun, leopard.name])
        .to eq([7, 'leopard', 'a spectral white leopard with luminous blue eyes'])
    end

    it 'matches the noun, case-insensitively' do
      expect(leopard.matches?('LEOPARD')).to be(true)
    end

    it 'matches the whole name without its article, ignoring extra spaces' do
      expect(leopard.matches?('  spectral  white leopard with luminous blue eyes ')).to be(true)
    end

    it 'matches a phrase of two or more whole words in the name' do
      expect(leopard.matches?('spectral white leopard')).to be(true)
      expect(leopard.matches?('luminous blue')).to be(true)
    end

    it 'does not match a single non-noun word, a partial word or a phrase out of order' do
      expect(leopard.matches?('eyes')).to be(false)
      expect(leopard.matches?('ectral white')).to be(false)
      expect(leopard.matches?('white spectral')).to be(false)
    end

    it 'does not match nil or a blank entry' do
      expect(leopard.matches?(nil)).to be(false)
      expect(leopard.matches?('   ')).to be(false)
    end

    it 'falls back to the noun when the name is nil' do
      nameless = described_class.new(8, 'leopard', nil)
      expect(nameless.matches?('leopard')).to be(true)
      expect(nameless.matches?('white leopard')).to be(false)
    end

    it 'ignores a leading article on the name and on the entry' do
      cat = described_class.new(9, 'cat', 'The Great Cat')
      expect(cat.matches?('great cat')).to be(true)
      expect(cat.matches?('the great cat')).to be(true)
      expect(cat.matches?('a great cat')).to be(true)
      expect(cat.matches?('great the cat')).to be(false)
    end

    it 'reports :dead only when built dead' do
      expect(leopard.crtr_flag?(:dead)).to be(false)
      corpse = described_class.new(10, 'leopard', 'a sinewy leopard', dead: true)
      expect(corpse.crtr_flag?(:dead)).to be(true)
      expect(corpse.crtr_flag?('dead')).to be(true)
    end

    it 'reports :hostile unless built with hostile: false' do
      expect(leopard.crtr_flag?(:hostile)).to be(true)
      expect(leopard.crtr_flag?('hostile')).to be(true)
      expect(described_class.new(10, 'warrior', 'an alfar warrior', hostile: false).crtr_flag?(:hostile)).to be(false)
    end

    it 'reads every other flag, known or not, as false' do
      corpse = described_class.new(10, 'leopard', 'a sinewy leopard', dead: true)
      expect(corpse.crtr_flag?(:stunned)).to be(false)
      expect(corpse.crtr_flag?(:sympathetic)).to be(false)
      expect(corpse.crtr_flag?(:no_such_flag)).to be(false)
    end

    it 'returns a strict boolean from crtr_flag? whatever dead: was given' do
      expect(described_class.new(11, 'rat', 'a rat', dead: 1).crtr_flag?(:dead)).to be(false)
      expect(described_class.new(12, 'rat', 'a rat', dead: nil).crtr_flag?(:dead)).to be(false)
    end

    it 'returns a strict boolean from crtr_flag? whatever hostile: was given' do
      expect(described_class.new(11, 'rat', 'a rat', hostile: 1).crtr_flag?(:hostile)).to be(false)
      expect(described_class.new(12, 'rat', 'a rat', hostile: nil).crtr_flag?(:hostile)).to be(false)
    end

    it 'answers flag_active? from the same flags as crtr_flag?' do
      corpse = described_class.new(10, 'leopard', 'a sinewy leopard', dead: true, hostile: false)
      expect(corpse.flag_active?(:dead)).to be(true)
      expect(corpse.flag_active?('dead')).to be(true)
      expect(corpse.flag_active?(:hostile)).to be(false)
      expect(leopard.flag_active?(:hostile)).to be(true)
      expect(leopard.flag_active?(:prone)).to be(false)
    end

    it 'is a valid target unless dead, hostile or not' do
      expect(leopard.valid_target?).to be(true)
      expect(described_class.new(10, 'warrior', 'an alfar warrior', hostile: false).valid_target?).to be(true)
      expect(described_class.new(11, 'leopard', 'a sinewy leopard', dead: true).valid_target?).to be(false)
    end

    it 'never matches a single word against a derived (legacy) noun' do
      legacy = described_class.new(13, 'eyes', 'a spectral white leopard with luminous blue eyes', noun_from_server: false)
      expect(legacy.matches?('eyes')).to be(false)
      expect(legacy.matches?('white leopard')).to be(true)
    end

    it 'resolves through the Creature roster by id' do
      Lich::DragonRealms::Creature._set_room([leopard])
      expect(Lich::DragonRealms::Creature[7]).to be(leopard)
    end
  end

  # Mirrors lich-5 CreatureBase targets / in_room / apply_filters, so a script
  # that drops or flips a filter gets a different roster back.
  describe Lich::DragonRealms::Creature do
    let(:live_rat) { Lich::DragonRealms::CreatureInstance.new(1, 'rat', 'a giant rat') }
    let(:dead_rat) { Lich::DragonRealms::CreatureInstance.new(2, 'rat', 'a giant rat', dead: true) }
    let(:guardian) { Lich::DragonRealms::CreatureInstance.new(3, 'warrior', 'an alfar warrior', hostile: false) }
    let(:dead_guardian) { Lich::DragonRealms::CreatureInstance.new(4, 'warrior', 'an alfar warrior', dead: true, hostile: false) }

    before(:each) { described_class._set_room([live_rat, dead_rat, guardian, dead_guardian]) }

    describe '.in_room' do
      it 'returns the whole roster, in seeded order, with no filter' do
        expect(described_class.in_room).to eq([live_rat, dead_rat, guardian, dead_guardian])
      end

      it 'keeps only the dead for :dead and only the living for :not_dead' do
        expect(described_class.in_room(:dead)).to eq([dead_rat, dead_guardian])
        expect(described_class.in_room(:not_dead)).to eq([live_rat, guardian])
      end

      it 'takes filters given as strings' do
        expect(described_class.in_room('dead')).to eq([dead_rat, dead_guardian])
        expect(described_class.in_room('not_dead')).to eq([live_rat, guardian])
      end

      it 'ANDs several filters' do
        expect(described_class.in_room(:not_dead, :hostile)).to eq([live_rat])
        expect(described_class.in_room(:dead, :not_hostile)).to eq([dead_guardian])
      end

      it 'returns [] for a known flag no creature has, and everyone for its negation' do
        expect(described_class.in_room(:prone)).to eq([])
        expect(described_class.in_room(:not_prone)).to eq([live_rat, dead_rat, guardian, dead_guardian])
      end

      # lich-5 builds its flag vocabulary from STATUS_DURATIONS too, which has had
      # 'enraged' since v5.26.0, the minimum Lich.
      it 'knows the enraged status, so :not_enraged keeps every creature that is not enraged' do
        expect(described_class.in_room(:enraged)).to eq([])
        expect(described_class.in_room(:not_enraged)).to eq([live_rat, dead_rat, guardian, dead_guardian])
      end

      it 'returns [] for an unknown filter, negated or not, whatever the other filters' do
        expect(described_class.in_room(:corpse)).to eq([])
        expect(described_class.in_room(:not_prnoe)).to eq([])
        expect(described_class.in_room(:not_dead, :not_prnoe)).to eq([])
      end

      it 'returns a new array, leaving the seeded roster untouched' do
        described_class.in_room << :stray
        expect(described_class.in_room).to eq([live_rat, dead_rat, guardian, dead_guardian])
      end

      it 'records each call\'s filters, even when nothing matches' do
        described_class.in_room(:dead)
        described_class.in_room(:corpse)
        described_class.in_room
        expect(described_class._in_room_filters).to eq([[:dead], [:corpse], []])
      end
    end

    describe '.targets' do
      it 'returns only the living, hostile creatures' do
        expect(described_class.targets).to eq([live_rat])
      end

      it 'applies filters after the hostile check' do
        expect(described_class.targets(:not_dead)).to eq([live_rat])
        expect(described_class.targets(:dead)).to eq([])
        expect(described_class.targets(:not_hostile)).to eq([])
      end

      it 'returns [] for an unknown filter, negated or not' do
        expect(described_class.targets(:corpse)).to eq([])
        expect(described_class.targets(:not_prnoe)).to eq([])
      end

      it 'records each call\'s filters, even when nothing matches' do
        described_class.targets
        described_class.targets(:dead)
        expect(described_class._targets_filters).to eq([[], [:dead]])
      end
    end

    # An OpenStruct answers nil to valid_target?, so it would drop out of
    # targets without a word and make a spec pass for the wrong reason.
    it 'refuses a roster entry that does not answer the flag queries' do
      rat = OpenStruct.new(id: 5, noun: 'rat', name: 'a giant rat')
      expect { described_class._set_room([live_rat, rat]) }.to raise_error(ArgumentError, /CreatureInstance/)
      expect(described_class.in_room).to eq([live_rat, dead_rat, guardian, dead_guardian])
    end

    # lich-5 lib/common/creature/creature_base.rb KNOWN_FLAG_NAMES, copied.
    it 'knows the same filter names as lich-5' do
      expect(described_class::KNOWN_FLAG_NAMES).to match_array(
        %w[immobilized webbed sleeping disoriented stunned rooted calm kneeling prone sitting flying hovering
           hidden breeze bind web entangle hypnotism mass_calm sleep enraged roundtime dazed silenced slowed crippled
           limb_favored amputated blind sunburst poisoned hostile disengaged dead sympathetic ascended inferior
           ascension_boss mini_boss challenging rider mount]
      )
    end
  end
end
